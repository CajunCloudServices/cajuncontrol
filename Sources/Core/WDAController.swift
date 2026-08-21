import Foundation

// Manages a WebDriverAgent session for a specific iOS simulator or real
// USB-connected device.
// Both simulators and real devices go through Appium: appium --port 4723
// No Accessibility permission needed. No mouse cursor movement.
actor WDAController {
    private let appiumPort = 4723
    private var sessionId: String?
    // Public read-only: true only if a session ID is cached (may still be alive or dead)
    var hasSessionId: Bool { sessionId != nil }
    private var lastLivenessCheck: Date?
    private let livenessCheckInterval: TimeInterval = 3.0  // 3s: catches kills without interfering with slow commands
    private let udid: String
    private let isSimulator: Bool
    // The OS version for this device (unused after direct-port removal, kept for init compat)
    private let deviceOSVersion: String?

    init(udid: String, isSimulator: Bool = true, deviceOSVersion: String? = nil) {
        self.udid = udid
        self.isSimulator = isSimulator
        self.deviceOSVersion = deviceOSVersion
    }

    // Creates or returns existing WDA session for this UDID (simulator via Appium)
    func ensureSession() async throws -> String {
        if let sid = sessionId {
            // Skip liveness check if we verified recently (5s cache)
            let shouldCheck = lastLivenessCheck.map { Date().timeIntervalSince($0) > livenessCheckInterval } ?? true
            if !shouldCheck {
                return sid  // Trust the cached session
            }
            // Verify session is still alive
            let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)")!
            var req = URLRequest(url: url)
            req.timeoutInterval = 3
            if let (_, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                lastLivenessCheck = Date()  // Update cache timestamp
                return sid
            }
            sessionId = nil  // mark as dead before creating new
            lastLivenessCheck = nil
        }
        // Create new session in a background task so the UI is never blocked on
        // Appium. If the first attempt fails, retry once after 5s to self-heal
        // transient Appium/device hiccups, then surface the error.
        // Single attempt — Appium's 5-minute wdaLaunchTimeout handles the wait internally.
        // Multiple attempts spawn duplicate xcodebuild processes causing reinstall loops.
        do {
            let sid = try await createSession()
            print("[WDAController] WDA session created for \(udid): \(sid)")
            sessionId = sid
            lastLivenessCheck = Date()
            return sid
        } catch WDAError.wdaNotInstalled(let reason) {
            throw WDAError.wdaNotInstalled(reason)
        } catch {
            throw error
        }
    }

    // Performs the Appium POST /session call on a background task (Task.detached)
    // so the main thread is never blocked on the network round-trip. Returns the
    // new session ID. Does not mutate actor state — the caller stores it.
    // Tunnel registry port used by `sudo appium driver run xcuitest tunnel-creation`
    private static let tunnelRegistryPort = 43000

    // Persistent xcodebuild processes keyed by UDID. Kept alive across sessions so
    // WDA never needs to reinstall — it only installs once when xcodebuild first runs.
    nonisolated(unsafe) private static var wdaProcesses: [String: Process] = [:]
    nonisolated(unsafe) private static let wdaProcessLock = NSLock()

    // Resolves the device's RemoteXPC IPv6 address from the local tunnel registry.
    // Returns nil if the tunnel isn't running (no registry or device not registered).
    private static func resolveDeviceIPv6(udid: String) async -> String? {
        let url = URL(string: "http://localhost:\(tunnelRegistryPort)/remotexpc/tunnels/\(udid)")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let addr = json["address"] as? String else { return nil }
        return addr
    }

    // Checks whether WDA is already serving at the given IPv6 address on port 8100.
    private static func wdaIsLive(ipv6: String) async -> Bool {
        guard let url = URL(string: "http://[\(ipv6)]:8100/status") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 3
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["value"] as? [String: Any])?["build"] != nil else { return false }
        return true
    }

    // Starts xcodebuild test-without-building for a given device if one isn't already
    // running. Stores the process in wdaProcesses so it outlives the actor and is
    // never started twice for the same device (avoiding reinstall loops).
    private static func launchWDAViaXcodebuild(udid: String, teamId: String) {
        wdaProcessLock.lock()
        defer { wdaProcessLock.unlock() }
        // Don't start a second xcodebuild if one is already running for this device
        if let existing = wdaProcesses[udid], existing.isRunning { return }
        let wdaPath = NSHomeDirectory() + "/.appium/node_modules/appium-xcuitest-driver/node_modules/appium-webdriveragent"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        proc.arguments = [
            "test-without-building",
            "-project", "\(wdaPath)/WebDriverAgent.xcodeproj",
            "-scheme", "WebDriverAgentRunner",
            "-destination", "id=\(udid)",
            "DEVELOPMENT_TEAM=\(teamId)",
            "CODE_SIGN_IDENTITY=Apple Development",
            "GCC_TREAT_WARNINGS_AS_ERRORS=0",
            "COMPILER_INDEX_STORE_ENABLE=NO"
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        wdaProcesses[udid] = proc
        print("[WDAController] xcodebuild started for \(udid) (PID \(proc.processIdentifier))")
    }

    // Public entry point for starting WDA via xcodebuild after install.
    static func launchWDAForUDID(udid: String, teamId: String) {
        launchWDAViaXcodebuild(udid: udid, teamId: teamId)
    }

    // Persist the working WDA URL so the next session skips xcodebuild entirely.
    static func saveCachedWDAUrl(udid: String, url: String) {
        let path = NSHomeDirectory() + "/.cajuncontrol/wda_url_\(udid).txt"
        try? url.write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func loadCachedWDAUrl(udid: String) -> String? {
        let path = NSHomeDirectory() + "/.cajuncontrol/wda_url_\(udid).txt"
        return try? String(contentsOfFile: path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Returns webDriverAgentUrl if the tunnel is up and WDA is already live, nil otherwise.
    // Nil = fall back to Appium's xcodebuild strategy.
    private static func resolveWDAUrlIfAvailable(udid: String) async -> String? {
        guard let ipv6 = await resolveDeviceIPv6(udid: udid) else { return nil }
        guard await wdaIsLive(ipv6: ipv6) else { return nil }
        return "http://[\(ipv6)]:8100"
    }

    // Ensures WDA is running on the device via its RemoteXPC tunnel IPv6 address.
    // Starts xcodebuild if WDA isn't already live. Returns the WDA base URL to use.
    // Uses the privileged helper (if installed) to create the tunnel automatically.
    private func ensureWDALive(udid: String, teamId: String) async throws -> String {
        // If the helper is installed, ask it to start the tunnel (no sudo needed).
        // Fire-and-forget: the helper manages the lifecycle; we just poll until it's up.
        if TunnelHelperClient.isInstalled {
            try? await TunnelHelperClient.startTunnel(udid: udid)
        }

        guard let ipv6 = await Self.resolveDeviceIPv6(udid: udid) else {
            throw WDAError.realDevicePrecondition(
                "RemoteXPC tunnel not running for device \(udid).\n\nCajunControl will manage this automatically after you approve the helper in System Settings → General → Login Items.")
        }
        let wdaURL = "http://[\(ipv6)]:8100"

        // Already live — skip xcodebuild
        if await Self.wdaIsLive(ipv6: ipv6) { return wdaURL }

        // Start xcodebuild to boot WDA (no-op if already running), then poll until ready
        print("[WDAController] Starting WDA via xcodebuild for \(udid)")
        Self.launchWDAViaXcodebuild(udid: udid, teamId: teamId)

        let deadline = Date().addingTimeInterval(120)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            if await Self.wdaIsLive(ipv6: ipv6) {
                print("[WDAController] WDA live at \(wdaURL)")
                return wdaURL
            }
        }
        throw WDAError.sessionFailedWithReason("WebDriverAgent failed to start within 120s. Make sure the tunnel is running and the phone is unlocked.")
    }

    private func createSession() async throws -> String {
        if !isSimulator {
            try await validateRealDevicePreconditions()
        }
        let udid = self.udid
        let isSimulator = self.isSimulator
        let port = appiumPort

        // Try to use tunnel (fast path). If not up, start tunnel via osascript admin dialog,
        // then use webDriverAgentUrl. This avoids xcodebuild reinstalling WDA every session.
        let wdaURL: String?
        let teamId = CajunControlConfig.shared.xcodeTeamId ?? "JC8F4BYH2N"
        if !isSimulator {
            // 1. Try the last known working URL (persisted to disk) — instant if WDA still alive
            if let cached = Self.loadCachedWDAUrl(udid: udid),
               await Self.wdaIsLive(ipv6: String(cached.dropFirst(8).dropLast(5))) {
                wdaURL = cached
            }
            // 2. Try tunnel registry
            else if let ipv6 = await TunnelHelperClient.resolveIPv6(udid: udid),
                    await Self.wdaIsLive(ipv6: ipv6) {
                wdaURL = "http://[\(ipv6)]:8100"
                Self.saveCachedWDAUrl(udid: udid, url: "http://[\(ipv6)]:8100")
            }
            // 3. Fall back to xcodebuild (slow — WDA not running)
            else {
                wdaURL = nil
            }
        } else {
            wdaURL = nil
        }

        let sid = try await Task.detached(priority: .userInitiated) {
            var alwaysMatch: [String: Any] = [
                "platformName": "iOS",
                "appium:automationName": "XCUITest",
                "appium:udid": udid,
                "appium:noReset": true,
                "appium:shouldWaitForQuiescence": false
            ]
            if !isSimulator {
                if let url = wdaURL {
                    // Tunnel is up and WDA is already running — connect directly, no reinstall
                    alwaysMatch["appium:webDriverAgentUrl"] = url
                } else {
                    // No tunnel — let Appium run xcodebuild test-without-building which
                    // handles RemoteXPC port forwarding internally. Single session, long timeout.
                    alwaysMatch["appium:usePrebuiltWDA"] = true
                    alwaysMatch["appium:updatedWDABundleId"] = "com.facebook.WebDriverAgentRunner"
                    alwaysMatch["appium:wdaLaunchTimeout"] = 300000
                    alwaysMatch["appium:wdaConnectionTimeout"] = 300000
                    alwaysMatch["appium:xcodeOrgId"] = teamId
                    alwaysMatch["appium:xcodeSigningId"] = "Apple Development"
                }
            }
            let body: [String: Any] = ["capabilities": ["alwaysMatch": alwaysMatch]]
            let url = URL(string: "http://localhost:\(port)/session")!
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.timeoutInterval = 160

            // Perform the /session POST. Success carries a sessionId; failure
            // carries Appium's real error body, whose message often names the
            // cause (e.g. WDA "not installed"). Surface that reason so
            // install-missing failures are detected and never blindly retried.
            let data: Data
            do {
                let (d, _) = try await URLSession.shared.data(for: req)
                data = d
            } catch let urlError as URLError where urlError.code == .cannotConnectToHost || urlError.code == .networkConnectionLost {
                throw WDAError.sessionFailedWithReason("Appium isn't running on port \(port). Restart CajunControl — it starts Appium automatically.")
            } catch {
                throw WDAError.sessionFailedWithReason(error.localizedDescription)
            }
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let value = json?["value"] as? [String: Any]
            if let sid = value?["sessionId"] as? String {
                // If Appium used xcodebuild (usePrebuiltWDA), save the WDA URL from caps
                // so the next session can skip xcodebuild entirely.
                if !isSimulator, wdaURL == nil,
                   let caps = value?["capabilities"] as? [String: Any],
                   let wdaUrlFromCaps = caps["webDriverAgentUrl"] as? String {
                    WDAController.saveCachedWDAUrl(udid: udid, url: wdaUrlFromCaps)
                }
                return sid
            }
            let reason = Self.appiumErrorMessage(from: data)
            if Self.isWDAInstallMissing(reason) {
                throw WDAError.wdaNotInstalled(reason)
            }
            throw WDAError.sessionFailedWithReason(reason)
        }.value
        return sid
    }

    // Extracts the human-readable failure reason from Appium's /session response
    // body ({"value":{"message":"…"}}), falling back to the raw body text. Lets
    // the real error (e.g. WDA "not installed") surface instead of an opaque
    // "session could not be created".
    private static func appiumErrorMessage(from data: Data) -> String {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let value = json["value"] as? [String: Any],
           let msg = value["message"] as? String, !msg.isEmpty {
            return msg
        }
        let raw = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.isEmpty ? "WebDriverAgent session could not be created" : raw
    }

    // True when an Appium/WDA error means WebDriverAgent isn't installed on the
    // device (Appium reports this as "… not installed" or "… bundle not found").
    // Such failures are deterministic — retrying can't fix them — so callers
    // surface the install prompt instead of retrying.
    static func isWDAInstallMissing(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("not installed") || lower.contains("bundle not found")
    }

    // Preflight checks for real-device sessions. Since the session reuses the
    // preinstalled WDA (usePreinstalledWDA), no build or signing happens here —
    // but the device must still be connected and paired. The xcodebuild/team
    // checks are retained as a fail-fast hint for the legacy build path. Fails
    // fast with a clear message instead of letting Appium surface an opaque error.
    private func validateRealDevicePreconditions() async throws {
        guard await Self.executablePath("xcodebuild") != nil else {
            throw WDAError.realDevicePrecondition(
                "xcodebuild not found. Install Xcode, or run 'xcode-select --install' to install Command Line Tools.")
        }
        guard CajunControlConfig.shared.xcodeTeamId != nil else {
            throw WDAError.realDevicePrecondition(
                "No Apple Development team ID found. Add a Development certificate in Xcode (Settings/Accounts), or set \"xcodeTeamId\" in ~/.cajuncontrol/config.json.")
        }
        guard await Self.realDeviceConnected(udid: udid) else {
            throw WDAError.realDevicePrecondition(
                "Real device \(udid) is not connected. Plug it in, unlock it, and tap \"Trust\" on the \"Trust This Computer?\" prompt — or target a booted simulator instead.")
        }
    }

    // Resolves the full path to a developer tool (e.g. xcodebuild) via
    // `xcrun --find`, falling back to the standard /usr/bin location.
    private static func executablePath(_ name: String) async -> String? {
        let result = await runProcess(executable: "/usr/bin/xcrun", arguments: ["--find", name])
        if result.exitCode == 0 {
            let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty { return path }
        }
        let fallback = "/usr/bin/\(name)"
        return FileManager.default.isExecutableFile(atPath: fallback) ? fallback : nil
    }

    // True when the given UDID shows up in `xcrun devicectl list devices` as
    // paired and reachable (physically connected or over WiFi, not offline).
    private static func realDeviceConnected(udid: String) async -> Bool {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        let result = await runProcess(executable: "/usr/bin/xcrun",
                                      arguments: ["devicectl", "list", "devices", "--json-output", tmpURL.path])
        guard result.exitCode == 0,
              let data = try? Data(contentsOf: tmpURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["result"] as? [String: Any],
              let devices = list["devices"] as? [[String: Any]] else { return false }
        for dev in devices {
            let conn  = dev["connectionProperties"] as? [String: Any] ?? [:]
            let hw    = dev["hardwareProperties"] as? [String: Any] ?? [:]
            guard let devUDID = hw["udid"] as? String, devUDID == udid else { continue }
            let pairingState = conn["pairingState"] as? String ?? ""
            // Accept any paired device regardless of tunnelState — "unavailable" just means
            // the RemoteXPC tunnel hasn't been created yet, not that the device is disconnected.
            if pairingState == "paired" {
                return true
            }
        }
        return false
    }

    // Runs a subprocess to completion (with a timeout guard) and returns its
    // exit status plus stdout. Runs on a background queue so the actor is never
    // blocked on a process that may not return.
    private static func runProcess(executable: String, arguments: [String], timeout: TimeInterval = 10) async -> (exitCode: Int32, output: String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                let out = Pipe()
                proc.standardOutput = out
                proc.standardError = Pipe()
                do { try proc.run() } catch {
                    cont.resume(returning: (127, error.localizedDescription))
                    return
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if proc.isRunning { proc.terminate() }
                }
                proc.waitUntilExit()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                cont.resume(returning: (proc.terminationStatus, String(data: data, encoding: .utf8) ?? ""))
            }
        }
    }

    // Returns the correct base URL + session ID for WDA HTTP calls,
    // routing simulators through Appium and real devices straight to WDA.
    private func wdaBaseURL() async throws -> (base: String, sid: String) {
        // Both simulators and real devices go through Appium.
        // Real devices use RemoteXPC tunneling — direct port scan doesn't work.
        let sid = try await ensureSession()
        return ("http://localhost:\(appiumPort)", sid)
    }

    func getScreenSize() async throws -> (width: Int, height: Int) {
        let (base, sid) = try await wdaBaseURL()
        var req = URLRequest(url: URL(string: "\(base)/session/\(sid)/window/size")!)
        req.timeoutInterval = 10
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let val = json["value"] as? [String: Any],
              let w = val["width"] as? Double, let h = val["height"] as? Double else {
            throw WDAError.requestFailed("window/size failed")
        }
        return (Int(w), Int(h))
    }

    func tap(x: Int, y: Int) async throws {
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "actions", body: tapBody(x: x, y: y))
    }

    private func tapBody(x: Int, y: Int) -> [String: Any] {
        return [
            "actions": [[
                "type": "pointer", "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 80],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
    }

    // Long press: same as tap but with longer pause
    func longPress(x: Int, y: Int, durationMs: Int = 1000) async throws {
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer", "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": durationMs],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "actions", body: body)
    }

    // Double tap
    func doubleTap(x: Int, y: Int) async throws {
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer", "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 50],
                    ["type": "pointerUp", "button": 0],
                    ["type": "pause", "duration": 80],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 50],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "actions", body: body)
    }

    // Pinch gesture (scale < 1 = pinch in/zoom out, scale > 1 = spread/zoom in)
    func pinch(x: Int, y: Int, scale: Double, durationMs: Int = 500) async throws {
        // Use a fixed 100pt base radius. scale>1 spreads fingers (zoom in), scale<1 closes them (zoom out).
        // Clamp end radius so fingers don't go negative or off-screen.
        let baseRadius = 100.0
        let endRadius = max(10.0, baseRadius * scale)
        let body: [String: Any] = [
            "actions": [
                [
                    "type": "pointer", "id": "finger1",
                    "parameters": ["pointerType": "touch"],
                    "actions": [
                        ["type": "pointerMove", "duration": 0, "x": Int(Double(x) - baseRadius), "y": y],
                        ["type": "pointerDown", "button": 0],
                        ["type": "pointerMove", "duration": durationMs, "x": max(0, Int(Double(x) - endRadius)), "y": y],
                        ["type": "pointerUp", "button": 0]
                    ]
                ],
                [
                    "type": "pointer", "id": "finger2",
                    "parameters": ["pointerType": "touch"],
                    "actions": [
                        ["type": "pointerMove", "duration": 0, "x": Int(Double(x) + baseRadius), "y": y],
                        ["type": "pointerDown", "button": 0],
                        ["type": "pointerMove", "duration": durationMs, "x": min(2000, Int(Double(x) + endRadius)), "y": y],
                        ["type": "pointerUp", "button": 0]
                    ]
                ]
            ]
        ]
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "actions", body: body)
    }

    // Shake the device (mobile: shake has no arguments)
    func shake() async throws {
        let (base, sid) = try await wdaBaseURL()
        let body: [String: Any] = ["script": "mobile: shake", "args": []]
        try await postToWDA(baseURL: base, sid: sid, path: "execute/sync", body: body)
    }

    // Press hardware key
    // Uses "mobile: pressButton" via execute/sync — the correct Appium 3.x
    // primitive. WDA supports only: home, volumeup, volumedown (real devices),
    // action, camera. There is no "power"/"snapshot" button; the power/lock
    // action maps to "mobile: lock".
    func pressKey(_ key: String) async throws {
        let (base, sid) = try await wdaBaseURL()
        let body: [String: Any]
        switch key.lowercased() {
        case "home":
            body = ["script": "mobile: pressButton", "args": [["name": "home"]]]
        case "volumeup":
            body = ["script": "mobile: pressButton", "args": [["name": "volumeup"]]]
        case "volumedown":
            body = ["script": "mobile: pressButton", "args": [["name": "volumedown"]]]
        case "power", "lock":
            // No pressButton "power" name exists in WDA — lock/unlock is mobile: lock.
            body = ["script": "mobile: lock", "args": []]
        default:
            // Pass through other valid names (action, camera); WDA validates the rest.
            body = ["script": "mobile: pressButton", "args": [["name": key.lowercased()]]]
        }
        try await postToWDA(baseURL: base, sid: sid, path: "execute/sync", body: body)
    }

    // Set device orientation
    func setOrientation(_ orientation: String) async throws {
        // WDA orientation values: PORTRAIT, LANDSCAPE, UIA_DEVICE_ORIENTATION_LANDSCAPELEFT, etc.
        let wdaOrientation: String
        switch orientation.lowercased() {
        case "portrait":         wdaOrientation = "PORTRAIT"
        case "landscape", "landscape_left": wdaOrientation = "LANDSCAPE"
        case "landscape_right":  wdaOrientation = "UIA_DEVICE_ORIENTATION_LANDSCAPERIGHT"
        case "portrait_upside_down": wdaOrientation = "UIA_DEVICE_ORIENTATION_PORTRAIT_UPSIDEDOWN"
        default:                 wdaOrientation = orientation.uppercased()
        }
        // Standard WebDriver orientation endpoint (Appium proxies this)
        let body = ["orientation": wdaOrientation]
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "orientation", body: body)
    }

    // Find element by text/label/accessibility_id, returns center coords or nil
    func findElement(text: String? = nil, label: String? = nil, accessibilityId: String? = nil, partialMatch: Bool = true) async throws -> (x: Int, y: Int, width: Int, height: Int)? {
        let (base, sid) = try await wdaBaseURL()
        // Use WDA /element with appropriate strategy
        let (strategy, value): (String, String)
        if let aid = accessibilityId {
            (strategy, value) = ("accessibility id", aid)
        } else if let t = text ?? label {
            (strategy, value) = (partialMatch ? "-ios predicate string" : "accessibility id",
                                  partialMatch ? "label CONTAINS[c] '\(t.replacingOccurrences(of: "'", with: "''"))' OR name CONTAINS[c] '\(t.replacingOccurrences(of: "'", with: "''"))'" : t)
        } else {
            return nil
        }
        let body: [String: Any] = ["using": strategy, "value": value]
        let url = URL(string: "\(base)/session/\(sid)/element")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let valueDict = json?["value"] as? [String: Any]
        let wdaError = valueDict?["error"] as? String

        // Genuine "no such element": W3C error name, or legacy JSONWire status 7.
        // (HTTP status alone is ambiguous — a dead session also returns 404.)
        if wdaError == "no such element" || (json?["status"] as? Int) == 7 {
            return nil
        }
        // Anything else that isn't a clean 200-with-element is a WDA call failure.
        guard status == 200,
              let elementId = valueDict?["ELEMENT"] as? String ?? (valueDict?["element-6066-11e4-a52e-4f735466cecf"] as? String)
        else {
            throw WDAError.requestFailed("element find failed (HTTP \(status)): \(String(data: data, encoding: .utf8) ?? "no response body")")
        }

        // Get element rect
        guard let rectUrl = URL(string: "\(base)/session/\(sid)/element/\(elementId)/rect") else {
            throw WDAError.malformedURL("element rect URL could not be constructed from elementId \(elementId) (base: \(base), sid: \(sid))")
        }
        var rectReq = URLRequest(url: rectUrl)
        rectReq.timeoutInterval = 10
        let (rectData, rectResp) = try await URLSession.shared.data(for: rectReq)
        let rectStatus = (rectResp as? HTTPURLResponse)?.statusCode ?? -1
        guard rectStatus == 200,
              let rectJson = try? JSONSerialization.jsonObject(with: rectData) as? [String: Any],
              let rect = rectJson["value"] as? [String: Any],
              let ex = rect["x"] as? Double, let ey = rect["y"] as? Double,
              let ew = rect["width"] as? Double, let eh = rect["height"] as? Double
        else {
            throw WDAError.requestFailed("element rect failed (HTTP \(rectStatus)): \(String(data: rectData, encoding: .utf8) ?? "no response body")")
        }
        return (x: Int(ex + ew/2), y: Int(ey + eh/2), width: Int(ew), height: Int(eh))
    }

    // Tap element by text (finds then taps center)
    func tapElement(text: String, partialMatch: Bool = true) async throws -> Bool {
        guard let pt = try await findElement(text: text, partialMatch: partialMatch) else { return false }
        try await tap(x: pt.x, y: pt.y)
        return true
    }

    // Dismiss a system alert by tapping its button. If the button isn't found
    // (no alert present, or a different button label), fails silently.
    func dismissAlert(button: String = "OK") async throws {
        _ = try? await tapElement(text: button)
    }

    func acceptAlert() async throws {
        try await dismissAlert(button: "OK")
    }

    func denyAlert() async throws {
        try await dismissAlert(button: "Don't Allow")
    }

    // Scroll until element with given text is visible, then return its coords
    func scrollToElement(text: String, direction: String = "down", maxScrolls: Int = 10) async throws -> (x: Int, y: Int)? {
        // Use relative coordinates (40% of screen) so scrolling works on any device size
        let (fx, fy, tx, ty): (Int, Int, Int, Int)
        switch direction.lowercased() {
        case "up":    (fx, fy, tx, ty) = (50, 35, 50, 65)   // percentages mapped below
        case "left":  (fx, fy, tx, ty) = (70, 50, 30, 50)
        case "right": (fx, fy, tx, ty) = (30, 50, 70, 50)
        default:      (fx, fy, tx, ty) = (50, 65, 50, 35)   // down
        }
        // Get actual window size from WDA for accurate scroll coordinates
        var screenW = 390, screenH = 844  // fallback
        let (base, sid) = try await wdaBaseURL()
        if let sizeUrl = URL(string: "\(base)/session/\(sid)/window/size") {
            var req = URLRequest(url: sizeUrl); req.timeoutInterval = 5
            if let (sizeData, _) = try? await URLSession.shared.data(for: req),
               let sizeJson = try? JSONSerialization.jsonObject(with: sizeData) as? [String: Any],
               let val = sizeJson["value"] as? [String: Any],
               let w = val["width"] as? Double, let h = val["height"] as? Double {
                screenW = Int(w); screenH = Int(h)
            }
        }
        let sfx = fx * screenW / 100, sfy = fy * screenH / 100
        let stx = tx * screenW / 100, sty = ty * screenH / 100

        for _ in 0..<maxScrolls {
            if let pt = try await findElement(text: text) { return (pt.x, pt.y) }
            try await swipe(fromX: sfx, fromY: sfy, toX: stx, toY: sty, durationMs: 300)
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        return try await findElement(text: text).map { ($0.x, $0.y) }
    }

    // Generic scroll in the given direction. Uses WDA's mobile:scroll command
    // with a direction parameter (not element-based, so no element reference is
    // needed — avoids invalid-element errors). Mirrors the execute/sync call
    // pattern used by pressHomeButton/launchAppViaWDA. Falls back to a
    // coordinate swipe (same approach as the swipe endpoint) if mobile:scroll
    // is unavailable on the session.
    func scrollInDirection(_ direction: String) async throws {
        let dir = direction.lowercased()
        guard ["up", "down", "left", "right"].contains(dir) else {
            throw WDAError.invalidDirection(direction)
        }
        let (base, sid) = try await wdaBaseURL()
        let body: [String: Any] = [
            "script": "mobile: scroll",
            "args": [["direction": dir, "duration": 300]]
        ]
        do {
            try await postToWDA(baseURL: base, sid: sid, path: "execute/sync", body: body)
        } catch {
            // Fallback: swipe across the screen center. Uses a hardcoded size
            // instead of WDA's window/size so the scroll still works if that
            // call fails too (both simulators here are ~402x874 points).
            let sz: (width: Int, height: Int)
            if let w = try? await getScreenSize(), w.width > 0, w.height > 0 {
                sz = w
            } else {
                sz = (402, 874)
            }
            let cx = sz.width / 2, cy = sz.height / 2
            let (fx, fy, tx, ty): (Int, Int, Int, Int)
            switch dir {
            case "up":    (fx, fy, tx, ty) = (cx, cy+200, cx, cy-200)
            case "down":  (fx, fy, tx, ty) = (cx, cy-200, cx, cy+200)
            case "left":  (fx, fy, tx, ty) = (cx+200, cy, cx-200, cy)
            default:      (fx, fy, tx, ty) = (cx-200, cy, cx+200, cy)
            }
            try await swipe(fromX: fx, fromY: fy, toX: tx, toY: ty, durationMs: 300)
        }
    }

    func scrollDown() async throws  { try await scrollInDirection("down") }
    func scrollUp() async throws    { try await scrollInDirection("up") }
    func scrollLeft() async throws  { try await scrollInDirection("left") }
    func scrollRight() async throws { try await scrollInDirection("right") }

    // Assert element exists — WDA/network failures propagate immediately so the
    // caller can surface a real error (500); only a genuine "element not found"
    // result throws WDAError.elementNotFound after the timeout.
    func assertExists(text: String, timeoutMs: Int = 5000) async throws -> (x: Int, y: Int) {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            if let pt = try await findElement(text: text) { return (pt.x, pt.y) }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw WDAError.elementNotFound(text)
    }

    func assertNotExists(text: String, timeoutMs: Int = 3000) async throws {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            if try await findElement(text: text) == nil { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw WDAError.elementStillPresent(text)
    }

    func swipe(fromX: Int, fromY: Int, toX: Int, toY: Int, durationMs: Int) async throws {
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer",
                "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": fromX, "y": fromY],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pointerMove", "duration": durationMs, "x": toX, "y": toY],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "actions", body: body)
    }

    func typeText(_ text: String) async throws {
        // Find active element and type
        let body: [String: Any] = ["text": text, "value": Array(text).map(String.init)]
        let (base, sid) = try await wdaBaseURL()
        try await postToWDA(baseURL: base, sid: sid, path: "keys", body: body)
    }

    // Press a special keyboard key. Supported keys: return, tab, delete, escape.
    // Maps each key to its WebDriver unicode code point and types it via the
    // active keyboard session.
    func pressKeyboardKey(_ key: String) async throws {
        let unicode: String
        switch key.lowercased() {
        case "return":      unicode = "\u{E006}" // WebDriver Return
        case "enter":       unicode = "\u{E007}" // WebDriver Enter
        case "tab":         unicode = "\u{E004}" // WebDriver Tab
        case "delete":      unicode = "\u{E003}" // WebDriver Backspace (delete)
        case "escape":      unicode = "\u{E00C}" // WebDriver Escape
        default:            throw WDAError.unsupportedKey(key)
        }
        try await typeText(unicode)
    }

    func getUITree() async throws -> String {
        let (base, sid) = try await wdaBaseURL()
        let url = URL(string: "\(base)/session/\(sid)/source")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            // Non-200 means session is dead — clear it so next call recreates
            sessionId = nil
            lastLivenessCheck = nil
            throw WDAError.requestFailed("ui tree failed (HTTP \(status)): \(String(data: data, encoding: .utf8) ?? "no response body")")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let src = json["value"] as? String, !src.isEmpty else {
            throw WDAError.requestFailed("ui tree decode failed: \(String(data: data, encoding: .utf8) ?? "no response body")")
        }
        return src
    }

    // Press the iOS home button (returns to home screen)
    func pressHomeButton() async throws {
        let (base, sid) = try await wdaBaseURL()
        // pressButton is the correct WDA path for hardware buttons
        try await postToWDA(baseURL: base, sid: sid, path: "execute/sync", body: ["script": "mobile: pressButton", "args": [["name": "home"]]])
    }

    // Dismiss the software keyboard
    func dismissKeyboard() async throws {
        let (base, sid) = try await wdaBaseURL()
        // Appium's hideKeyboard endpoint
        try await postToWDA(baseURL: base, sid: sid, path: "appium/device/hide_keyboard", body: [:])
    }

    func deleteSession() async {
        guard let sid = sessionId else { return }
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)")!
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        _ = try? await URLSession.shared.data(for: req)
        sessionId = nil
        lastLivenessCheck = nil
    }

    // Takes a screenshot through the active WDA session.
    // Both simulators and real devices go through Appium, returning base64 JSON.
    func screenshotViaWDA() async throws -> Data {
        let sid = try await ensureSession()
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)/screenshot")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            // Non-200 means session is dead — clear it so next call recreates
            sessionId = nil
            lastLivenessCheck = nil
            throw WDAError.requestFailed("screenshot HTTP error")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let b64 = json["value"] as? String,
              let pngData = Data(base64Encoded: b64) else {
            throw WDAError.requestFailed("screenshot decode failed")
        }
        return pngData
    }

    func launchAppViaWDA(bundleId: String) async throws {
        let (base, sid) = try await wdaBaseURL()
        // Appium 3.x: mobile: launchApp via execute/sync
        let body: [String: Any] = ["script": "mobile: launchApp", "args": [["bundleId": bundleId]]]
        try await postToWDA(baseURL: base, sid: sid, path: "execute/sync", body: body)
    }

    func terminateAppViaWDA(bundleId: String) async throws {
        let (base, sid) = try await wdaBaseURL()
        let body: [String: Any] = ["bundleId": bundleId]
        // Appium 3.x: mobile: terminateApp via execute/sync
        let execBody: [String: Any] = ["script": "mobile: terminateApp", "args": [body]]
        try await postToWDA(baseURL: base, sid: sid, path: "execute/sync", body: execBody)
    }

    // Executes a WDA script (e.g. "mobile: batteryInfo") via execute/sync and
    // returns the decoded "value" field from the response.
    func executeScript(_ script: String, args: [Any] = []) async throws -> Any? {
        let (base, sid) = try await wdaBaseURL()
        let body: [String: Any] = ["script": script, "args": args]
        let url = URL(string: "\(base)/session/\(sid)/execute/sync")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WDAError.requestFailed("executeScript failed")
        }
        return json["value"]
    }

    // Returns battery info from WDA: {"level": 0.85, "state": 2}
    // state: 1=unplugged, 2=charging, 3=full. Falls back to level -1/state 0 on failure.
    func getBatteryInfo() async throws -> [String: Double] {
        guard let result = try await executeScript("mobile: batteryInfo") as? [String: Any] else {
            return ["level": -1, "state": 0]
        }
        // Extract level and state as Double for Sendable compliance
        let level = (result["level"] as? Double) ?? -1
        let state = (result["state"] as? Double) ?? 0
        return ["level": level, "state": state]
    }

    private func postToWDA(baseURL: String, sid: String, path: String, body: [String: Any]) async throws {
        let url = URL(string: "\(baseURL)/session/\(sid)/\(path)")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            sessionId = nil  // forces recreation on next call
            lastLivenessCheck = nil
            let msg = String(data: data, encoding: .utf8) ?? "unknown error"
            throw WDAError.requestFailed(msg)
        }
    }
}

enum WDAError: Error, Sendable {
    case sessionFailed
    case sessionFailedWithReason(String)
    // WebDriverAgent isn't installed on the device — deterministic, never retried.
    case wdaNotInstalled(String)
    case requestFailed(String)
    case elementNotFound(String)
    case elementStillPresent(String)
    case unsupportedKey(String)
    case invalidDirection(String)
    case malformedURL(String)
    case realDevicePrecondition(String)
}

extension WDAError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .sessionFailed:                  return "WebDriverAgent session could not be created"
        case .sessionFailedWithReason(let r): return r
        case .wdaNotInstalled(let m):         return m
        case .requestFailed(let m):           return m
        case .elementNotFound(let t):         return "Element not found: \(t)"
        case .elementStillPresent(let t):     return "Element still present: \(t)"
        case .unsupportedKey(let k):          return "Unsupported key: \(k)"
        case .invalidDirection(let d):        return "Invalid scroll direction: \(d)"
        case .malformedURL(let u):            return "Malformed URL: \(u)"
        case .realDevicePrecondition(let m):  return m
        }
    }
}
