import Foundation

// Cap any single simctl invocation at 30s so a hung process can't block an HTTP request forever.
private let simctlTimeout: TimeInterval = 30

@MainActor
final class SimulatorController: ObservableObject {
    @Published var devices: [SimDevice] = []
    @Published var selectedDeviceId: String?
    @Published var isRefreshing = false
    
    nonisolated func runSimctl(_ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl"] + args
            let pipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = errPipe
            // Drain stderr asynchronously to prevent pipe deadlock on large output
            errPipe.fileHandleForReading.readabilityHandler = { fh in _ = fh.availableData }
            let completion = TimedOutBox()
            // Terminate a hung simctl after 30s so the HTTP request fails fast instead of blocking forever.
            DispatchQueue.global().asyncAfter(deadline: .now() + simctlTimeout) {
                guard completion.claim() else { return }
                errPipe.fileHandleForReading.readabilityHandler = nil
                if proc.isRunning { proc.terminate() }
                cont.resume(throwing: SimctlError.timedOut)
            }
            proc.terminationHandler = { _ in
                errPipe.fileHandleForReading.readabilityHandler = nil
                guard completion.claim() else { return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: data, encoding: .utf8) ?? ""
                cont.resume(returning: out)
            }
            do {
                try proc.run()
            } catch {
                guard completion.claim() else { return }
                cont.resume(throwing: error)
            }
        }
    }
    
    nonisolated func runSimctlWithExitCode(_ args: [String]) async throws -> (output: String, exitCode: Int32) {
        try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl"] + args
            let pipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = errPipe
            errPipe.fileHandleForReading.readabilityHandler = { fh in _ = fh.availableData }
            let completion = TimedOutBox()
            DispatchQueue.global().asyncAfter(deadline: .now() + simctlTimeout) {
                guard completion.claim() else { return }
                errPipe.fileHandleForReading.readabilityHandler = nil
                if proc.isRunning { proc.terminate() }
                cont.resume(throwing: SimctlError.timedOut)
            }
            proc.terminationHandler = { p in
                errPipe.fileHandleForReading.readabilityHandler = nil
                guard completion.claim() else { return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: data, encoding: .utf8) ?? ""
                cont.resume(returning: (out, p.terminationStatus))
            }
            do {
                try proc.run()
            } catch {
                guard completion.claim() else { return }
                cont.resume(throwing: error)
            }
        }
    }
    
    func refresh() async {
        guard !isRefreshing else { return }  // prevent concurrent xctrace processes
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let json = try await runSimctl(["list", "devices", "--json"])
            guard let data = json.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let devicesMap = obj["devices"] as? [String: [[String: Any]]] else { return }
            
            var result: [SimDevice] = []
            for (runtime, devArr) in devicesMap {
                for d in devArr {
                    guard let udid = d["udid"] as? String,
                          let name = d["name"] as? String,
                          let state = d["state"] as? String,
                          let available = d["isAvailable"] as? Bool,
                          available else { continue }
                    result.append(SimDevice(udid: udid, name: name, state: state, runtime: runtime, isSimulator: true))
                }
            }
            
            // Merge real USB devices
            let realDevices = (try? await listRealDevicesRaw()) ?? []
            // Avoid duplicates if a device shows in both (shouldn't happen)
            let simulatorUDIDs = Set(result.map { $0.udid })
            for d in realDevices where !simulatorUDIDs.contains(d.udid) {
                result.append(d)
            }
            
            devices = result.sorted {
                // Real devices first, then simulators
                if $0.isSimulator != $1.isSimulator { return !$0.isSimulator }
                return $0.name < $1.name
            }
        } catch {}
    }
    
    // Lists real USB-connected devices via `xcrun xctrace list devices`.
    // Parsing is simpler than devicectl JSON: real device lines look like
    //   "Name (OS version) (UDID)"
    // and simulator lines contain the word "Simulator" — skip those.
    // Lists real USB/WiFi-connected devices via devicectl JSON.
    // Uses actual tunnelState and bootState — accurate when device is off or disconnected.
    nonisolated func listRealDevicesRaw() async throws -> [SimDevice] {
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["devicectl", "list", "devices", "--json-output", tmpURL.path]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()

            let timedOutBox = TimedOutBox()
            let procRef = proc
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                timedOutBox.set()
                if procRef.isRunning { procRef.terminate() }
            }
            proc.terminationHandler = { _ in
                if timedOutBox.value { cont.resume(returning: []); return }
                guard let data = try? Data(contentsOf: tmpURL),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let result = json["result"] as? [String: Any],
                      let devList = result["devices"] as? [[String: Any]] else {
                    cont.resume(returning: [])
                    return
                }
                var devices: [SimDevice] = []
                for dev in devList {
                    let props = dev["deviceProperties"] as? [String: Any] ?? [:]
                    let conn  = dev["connectionProperties"] as? [String: Any] ?? [:]
                    let hw    = dev["hardwareProperties"] as? [String: Any] ?? [:]

                    guard let name = props["name"] as? String,
                          let udid = hw["udid"] as? String else { continue }

                    // Only include paired, reachable devices
                    let pairingState = conn["pairingState"] as? String ?? ""
                    let tunnelState  = conn["tunnelState"]  as? String ?? ""
                    guard pairingState == "paired" else { continue }

                    // Map actual boot state — if tunnel is disconnected, device is offline
                    let bootState = props["bootState"] as? String ?? "shutdown"
                    let state: String
                    if tunnelState == "disconnected" || tunnelState == "unavailable" {
                        state = "Shutdown"  // unreachable — show as offline
                    } else if bootState == "booted" {
                        state = "Booted"
                    } else {
                        state = "Shutdown"
                    }

                    let osVersion = props["osVersionNumber"] as? String ?? "iOS"
                    devices.append(SimDevice(
                        udid: udid,
                        name: name,
                        state: state,
                        runtime: osVersion.hasPrefix("iOS") ? osVersion : "iOS \(osVersion)",
                        isSimulator: false
                    ))
                }
                cont.resume(returning: devices)
            }
            do { try proc.run() } catch { cont.resume(returning: []) }
        }
    }
    
    // True if the given UDID belongs to a simulator (defaults to true when unknown)
    func isSimulatorDevice(_ udid: String) -> Bool {
        return devices.first { $0.udid == udid }?.isSimulator ?? true
    }

    // For real devices: grab one JPEG frame from an MJPEG stream (e.g. MobAI's bridge)
    // Scans common ports for a multipart MJPEG stream and returns the first frame.
    // The scan is capped at 30s so a device with no active stream fails fast instead of
    // serially probing every port for up to 0.5s each (~150s worst case).
    nonisolated func screenshotFromMJPEGStream() async throws -> Data {
        let candidatePorts = [56362, 56363, 56360, 56361, 57362, 57363]
        let scanRange = Array(56300...56500) + Array(57300...57400)
        let allPorts = candidatePorts + scanRange.filter { !candidatePorts.contains($0) }
        let scanDeadline = Date().addingTimeInterval(30)

        for port in allPorts {
            guard Date() < scanDeadline else { break }
            guard let url = URL(string: "http://127.0.0.1:\(port)") else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 0.5
            req.setValue("", forHTTPHeaderField: "Accept")
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  data.count > 100 else { continue }

            // Check for MJPEG multipart boundary or raw JPEG
            let prefix = data.prefix(50)
            let isJPEG = prefix.starts(with: [0xFF, 0xD8, 0xFF])
            let isMJPEG = String(data: prefix, encoding: .ascii)?.contains("Boundary") == true
                       || String(data: prefix, encoding: .ascii)?.contains("boundary") == true

            if isJPEG {
                return data
            } else if isMJPEG || String(data: prefix, encoding: .ascii)?.contains("--") == true {
                // Parse multipart: find first JPEG frame
                if let jpegStart = findJPEGStart(in: data) {
                    let endMarker = Data([0xFF, 0xD9])
                    if let range = data.range(of: endMarker, in: jpegStart..<data.endIndex) {
                        return data[jpegStart..<range.upperBound]
                    }
                }
            }
        }
        throw CajunError.screenshotFailed
    }

    private nonisolated func findJPEGStart(in data: Data) -> Data.Index? {
        let jpegMagic = Data([0xFF, 0xD8, 0xFF])
        return data.range(of: jpegMagic)?.lowerBound
    }
    
    nonisolated func boot(_ udid: String) async throws {
        _ = try await runSimctl(["boot", udid])
    }
    
    nonisolated func shutdown(_ udid: String) async throws {
        _ = try await runSimctl(["shutdown", udid])
    }
    
    nonisolated func screenshot(_ udid: String) async throws -> Data {
        // simctl io does not support stdout; write to temp file
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl", "io", udid, "screenshot", tmpURL.path]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            proc.terminationHandler = { _ in
                do {
                    let data = try Data(contentsOf: tmpURL)
                    try? FileManager.default.removeItem(at: tmpURL)
                    cont.resume(returning: data)
                } catch {
                    cont.resume(throwing: CajunError.screenshotFailed)
                }
            }
            do { try proc.run() } catch { cont.resume(throwing: error) }
        }
    }
    
    nonisolated func launchApp(_ udid: String, bundleId: String) async throws {
        let (_, code) = try await runSimctlWithExitCode(["launch", udid, bundleId])
        if code != 0 { throw SimctlError.nonZeroExit(code, "launch failed") }
    }
    
    nonisolated func terminateApp(_ udid: String, bundleId: String) async throws {
        // code 1 = app wasn't running, that's OK
        _ = try await runSimctlWithExitCode(["terminate", udid, bundleId])
    }
    
    nonisolated func installApp(_ udid: String, path: String) async throws {
        let (_, code) = try await runSimctlWithExitCode(["install", udid, path])
        if code != 0 { throw SimctlError.nonZeroExit(code, "install failed") }
    }
    
    nonisolated func uninstallApp(_ udid: String, bundleId: String) async throws {
        let (_, code) = try await runSimctlWithExitCode(["uninstall", udid, bundleId])
        if code != 0 { throw SimctlError.nonZeroExit(code, "uninstall failed") }
    }
    
    nonisolated func listApps(_ udid: String) async throws -> [InstalledApp] {
        // simctl listapps outputs NeXTSTEP plist format; convert to JSON via plutil
        return try await withCheckedThrowingContinuation { cont in
            let simProc = Process()
            simProc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            simProc.arguments = ["simctl", "listapps", udid]
            let simPipe = Pipe()
            simProc.standardOutput = simPipe
            let simErrPipe = Pipe()
            simProc.standardError = simErrPipe
            simErrPipe.fileHandleForReading.readabilityHandler = { fh in _ = fh.availableData }  // drain to prevent deadlock

            let plutilProc = Process()
            plutilProc.executableURL = URL(fileURLWithPath: "/usr/bin/plutil")
            plutilProc.arguments = ["-convert", "json", "-o", "-", "-"]
            plutilProc.standardInput = simPipe
            let outPipe = Pipe()
            plutilProc.standardOutput = outPipe
            let plutilErrPipe = Pipe()
            plutilProc.standardError = plutilErrPipe
            plutilErrPipe.fileHandleForReading.readabilityHandler = { fh in _ = fh.availableData }  // drain

            plutilProc.terminationHandler = { _ in
                simErrPipe.fileHandleForReading.readabilityHandler = nil
                plutilErrPipe.fileHandleForReading.readabilityHandler = nil
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
                    cont.resume(returning: [])
                    return
                }
                let apps = obj.compactMap { (bundleId, info) -> InstalledApp? in
                    let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundleId
                    return InstalledApp(bundleId: bundleId, name: name)
                }.sorted { $0.name < $1.name }
                cont.resume(returning: apps)
            }
            do {
                try simProc.run()
                try plutilProc.run()
                // Do NOT call simProc.waitUntilExit() here — it blocks the continuation
                // thread and can deadlock if plutil's output pipe fills before simProc exits.
                // plutil's terminationHandler fires after it drains simPipe, which lets simProc exit naturally.
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
    
    nonisolated func openURL(_ url: String, udid: String) async throws {
        let (_, code) = try await runSimctlWithExitCode(["openurl", udid, url])
        if code != 0 { throw SimctlError.nonZeroExit(code, "openurl failed") }
    }
    
    nonisolated func setLocation(lat: Double, lon: Double, udid: String) async throws {
        let (_, code) = try await runSimctlWithExitCode(["location", udid, "set", "\(lat),\(lon)"])
        if code != 0 { throw SimctlError.nonZeroExit(code, "set location failed") }
    }
    
    nonisolated func clearLocation(udid: String) async throws {
        _ = try await runSimctlWithExitCode(["location", udid, "clear"])
    }
    
    nonisolated func pasteboardSet(_ text: String, udid: String) async throws {
        // Use pbcopy subcommand — pipe text via stdin
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl", "pbcopy", udid]
            let pipe = Pipe()
            proc.standardInput = pipe
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            // Use nonisolated(unsafe) to allow mutation across concurrent contexts safely here:
            // terminationHandler fires after proc.run() succeeds, so catch and handler are mutually exclusive.
            nonisolated(unsafe) var resumed = false
            proc.terminationHandler = { _ in
                if !resumed { resumed = true; cont.resume() }
            }
            do {
                try proc.run()
                // Write asynchronously to avoid blocking on large text
                DispatchQueue.global().async {
                    if let data = text.data(using: .utf8) {
                        // write() can raise EPIPE if simctl exits before reading; ignore it
                        try? pipe.fileHandleForWriting.write(contentsOf: data)
                    }
                    try? pipe.fileHandleForWriting.close()
                }
            } catch {
                if !resumed { resumed = true; cont.resume(throwing: error) }
            }
        }
    }
    
    nonisolated func pasteboardGet(udid: String) async throws -> String {
        return try await runSimctl(["pbpaste", udid])
    }
    
    nonisolated func pushNotification(udid: String, bundleId: String, payload: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: payload, options: .prettyPrinted)
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try data.write(to: tmpURL)
        let (_, code) = try await runSimctlWithExitCode(["push", udid, bundleId, tmpURL.path])
        try? FileManager.default.removeItem(at: tmpURL)
        if code != 0 { throw SimctlError.nonZeroExit(code, "push failed") }
    }
    
    nonisolated func privacy(action: String, service: String, bundleId: String, udid: String) async throws {
        // action: grant | revoke | reset
        // service: camera, microphone, photos, location, contacts, calendar, reminders, bluetooth, network, speech, notifications
        let (_, code) = try await runSimctlWithExitCode(["privacy", udid, action, service, bundleId])
        if code != 0 { throw SimctlError.nonZeroExit(code, "privacy \(action) failed") }
    }
    
    nonisolated func setStatusBar(udid: String, time: String? = "9:41", batteryState: String? = "charged", batteryLevel: Int? = 100, wifiBars: Int? = 3) async throws {
        var args = ["status_bar", udid, "override"]
        if let t = time         { args += ["--time", t] }
        if let s = batteryState { args += ["--batteryState", s] }
        if let l = batteryLevel { args += ["--batteryLevel", "\(l)"] }
        if let w = wifiBars     { args += ["--wifiBars", "\(w)"] }
        _ = try await runSimctl(args)
    }
    
    nonisolated func clearStatusBar(udid: String) async throws {
        _ = try await runSimctl(["status_bar", udid, "clear"])
    }
    
    func deviceInfo(udid: String) -> [String: String]? {
        return devices.first(where: { $0.udid == udid }).map { device in
            [
                "name": device.name,
                "udid": device.udid,
                "state": device.state,
                "os_version": device.osVersion,
                "runtime": device.runtime
            ]
        }
    }

    // Returns the logical (point) screen size for a simulator by looking up its
    // name in `xcrun simctl list devices --json` and mapping it to a known
    // resolution. Used as a reliable fallback for /screen_size when WDA is
    // unreachable. Returns nil for unknown/real devices.
    nonisolated func screenSizeForSimulator(udid: String) async -> (width: Int, height: Int)? {
        guard let json = try? await runSimctl(["list", "devices", "--json"]),
              let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devicesMap = obj["devices"] as? [String: [[String: Any]]] else {
            return nil
        }
        for (_, devArr) in devicesMap {
            for d in devArr {
                guard let ud = d["udid"] as? String, ud == udid,
                      let name = d["name"] as? String,
                      let size = SimulatorController.logicalSize(forDeviceName: name) else { continue }
                return size
            }
        }
        return nil
    }

    // Maps a simulator device name (e.g. "iPhone 17 Pro") to its logical point
    // size. Ordered most-specific-first so "iPhone 15 Pro Max" matches the
    // "15 pro max" entry before the generic "15" entry.
    static nonisolated func logicalSize(forDeviceName name: String) -> (width: Int, height: Int)? {
        let n = name.lowercased()
        let entries: [(key: String, size: (Int, Int))] = [
            // iPhone 17 line
            ("17 pro max", (440, 956)),
            ("17 air", (420, 914)),
            ("17 pro", (402, 874)),
            ("17", (402, 874)),
            // iPhone 16 line
            ("16 pro max", (440, 956)),
            ("16 plus", (430, 932)),
            ("16 pro", (402, 874)),
            ("16", (393, 852)),
            // iPhone 15 line
            ("15 pro max", (430, 932)),
            ("15 plus", (430, 932)),
            ("15 pro", (393, 852)),
            ("15", (393, 852)),
            // iPhone 14 line
            ("14 pro max", (428, 926)),
            ("14 plus", (430, 932)),
            ("14 pro", (393, 852)),
            ("14", (390, 844)),
            // iPhone 13 line
            ("13 pro max", (428, 926)),
            ("13 mini", (375, 812)),
            ("13 pro", (390, 844)),
            ("13", (390, 844)),
            // iPhone 12 line
            ("12 pro max", (428, 926)),
            ("12 mini", (375, 812)),
            ("12 pro", (390, 844)),
            ("12", (390, 844)),
            // iPhone 11 / X line
            ("11 pro max", (414, 896)),
            ("11 pro", (375, 812)),
            ("11", (414, 896)),
            ("xs max", (414, 896)),
            ("xs", (375, 812)),
            ("xr", (414, 896)),
            ("x", (375, 812)),
            // Older iPhone
            ("se", (375, 667)),
            ("8 plus", (414, 736)),
            ("8", (375, 667)),
            ("7 plus", (414, 736)),
            ("7", (375, 667)),
            ("6s plus", (414, 736)),
            ("6s", (375, 667)),
            ("6 plus", (414, 736)),
            ("6", (375, 667)),
            ("5", (320, 568)),
        ]
        for (key, size) in entries where n.contains(key) { return size }

        // iPads
        if n.contains("ipad pro") {
            return n.contains("12.9") ? (1024, 1366) : (834, 1194)
        }
        if n.contains("ipad air") { return (820, 1180) }
        if n.contains("ipad mini") { return (768, 1024) }
        if n.contains("ipad") { return (810, 1080) }
        return nil
    }
    
    nonisolated func eraseDevice(udid: String) async throws {
        _ = try await runSimctl(["erase", udid])
    }
    
    nonisolated func startVideoRecording(udid: String, outputPath: String) throws -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = ["simctl", "io", udid, "recordVideo", "--force", outputPath]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        return proc
    }
    
    nonisolated func stopVideoRecording(_ process: Process) {
        // simctl recordVideo finalizes the .mov file when it receives SIGINT
        process.interrupt()
        process.waitUntilExit()
    }
}

enum CajunError: Error, Sendable {
    case screenshotFailed
    case deviceNotFound
    case noSimulatorWindow
}

enum SimctlError: Error, Sendable {
    case nonZeroExit(Int32, String)
    case timedOut
}

// Thread-safe boolean box for xctrace timeout — avoids nonisolated(unsafe) data race
// between the DispatchQueue timer and the Process terminationHandler
final class TimedOutBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false
    var value: Bool { lock.withLock { _value } }
    func set() { lock.withLock { _value = true } }
    // Atomically claims the box; returns true only for the first caller. Used to
    // guarantee a continuation is resumed exactly once when a timeout timer races
    // a Process terminationHandler.
    @discardableResult
    func claim() -> Bool {
        lock.withLock {
            if _value { return false }
            _value = true
            return true
        }
    }
}
