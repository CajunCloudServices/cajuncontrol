import SwiftUI
import AppKit
import Observation

enum DeviceConnectionState: Equatable {
    case idle
    case connecting
    case installingWDA
    case ready
    case failed(String)
}

@Observable @MainActor final class AppModel {
    var deviceConnectionState: DeviceConnectionState = .idle
    var controller = SimulatorController()
    @ObservationIgnored lazy var poller: ScreenshotPoller = ScreenshotPoller(controller: controller)
    var server = LocalHTTPServer()
    var selectedDevice: SimDevice?
    var serverRunning = false
    var serverError: String?
    // WDAController is created per device when selected
    var wdaControllers: [String: WDAController] = [:]
    // Set when a real device is selected but WDA hasn't become ready within the timeout
    var wdaInstallBannerVisible = false
    // Live WDA readiness of the selected device. True once Appium negotiates a
    // session for it. Real devices only — always false for simulators. Drives
    // the main-view placeholder so it can explain what to do when a real
    // device is selected but WDA isn't connected.
    var selectedWDAReady = false
    // Specific error from WDA launch/connection (device not connected, WDA not
    // installed, session creation failed). Set so the UI can show an actionable
    // message instead of a spinner that spins forever. Cleared when a frame
    // arrives, WDA becomes ready, the user dismisses, or a new device is picked.
    var wdaError: String?
    private var wdaMonitorTask: Task<Void, Never>?
    // In-flight task that launches WDA on a real device and eagerly negotiates
    // the Appium session. Stored so it can be cancelled on device switch.
    private var wdaConnectTask: Task<Void, Never>?
    private var lastWDASessionError: String?
    private let wdaReadyTimeout: TimeInterval = 45
    
    func wdaController(for udid: String) -> WDAController {
        if let c = wdaControllers[udid] { return c }
        let device = controller.devices.first { $0.udid == udid }
        let isSimulator = device?.isSimulator ?? true
        let osVersion = device?.runtime.replacingOccurrences(of: "iOS ", with: "")  // "26.6"
        let c = WDAController(udid: udid, isSimulator: isSimulator, deviceOSVersion: osVersion)
        wdaControllers[udid] = c
        return c
    }

    // Logical screen size of the TARGET device for OCR coordinate scaling.
    // Looks up the target device's actual dimensions via WDA (authoritative for
    // both simulators and real devices), falling back to the pixel-derived
    // heuristic from the screenshot if WDA is unreachable. Never uses the
    // currently-selected device's size (poller.deviceSize).
    private func ocrTargetSize(udid: String, imageData: Data) async -> (width: Int, height: Int) {
        if let size = try? await wdaController(for: udid).getScreenSize(),
           size.width > 0, size.height > 0 {
            return size
        }
        return OCRController.devicePointSize(imageData: imageData)
    }
    
    func start() async {
        // Auto-start Appium if not running
        await AppiumManager.shared.ensureRunning()
        await controller.refresh()
        poller.onError = { [weak self] message in
            guard let self else { return }
            guard self.selectedDevice?.isSimulator == false else { return }
            if let message {
                self.reportWDAError(message)
            } else {
                self.wdaError = nil
                self.lastWDASessionError = nil
            }
        }
        server.simulatorController = controller
        server.tapHandler = { [weak self] udid, x, y in
            guard let self else { return }
            try await self.wdaController(for: udid).tap(x: x, y: y)
        }
        server.swipeHandler = { [weak self] udid, fromX, fromY, toX, toY, dur in
            guard let self else { return }
            try await self.wdaController(for: udid).swipe(fromX: fromX, fromY: fromY,
                                                          toX: toX, toY: toY,
                                                          durationMs: dur)
        }
        server.typeHandler = { [weak self] udid, text in
            guard let self else { return }
            try await self.wdaController(for: udid).typeText(text)
        }
        server.uiTreeHandler = { [weak self] udid in
            guard let self else { throw WDAError.requestFailed("app model unavailable") }
            return try await self.wdaController(for: udid).getUITree()
        }
        server.longPressHandler = { [weak self] udid, x, y, dur in
            guard let self else { return }
            try await self.wdaController(for: udid).longPress(x: x, y: y, durationMs: dur)
        }
        server.doubleTapHandler = { [weak self] udid, x, y in
            guard let self else { return }
            try await self.wdaController(for: udid).doubleTap(x: x, y: y)
        }
        server.pinchHandler = { [weak self] udid, x, y, scale in
            guard let self else { return }
            try await self.wdaController(for: udid).pinch(x: x, y: y, scale: scale)
        }
        server.pressKeyHandler = { [weak self] udid, key in
            guard let self else { return }
            try await self.wdaController(for: udid).pressKey(key)
        }
        server.orientationHandler = { [weak self] udid, orientation in
            guard let self else { return }
            try await self.wdaController(for: udid).setOrientation(orientation)
        }
        server.tapElementHandler = { [weak self] udid, text in
            guard let self else { return false }
            return try await self.wdaController(for: udid).tapElement(text: text)
        }
        server.findElementHandler = { [weak self] udid, text in
            guard let self else { return nil }
            let result = try await self.wdaController(for: udid).findElement(text: text)
            return result.map { ($0.x, $0.y, $0.width, $0.height) }
        }
        server.scrollToElementHandler = { [weak self] udid, text, dir in
            guard let self else { return nil }
            return try await self.wdaController(for: udid).scrollToElement(text: text, direction: dir)
        }
        server.scrollHandler = { [weak self] udid, direction in
            guard let self else { return }
            try await self.wdaController(for: udid).scrollInDirection(direction)
        }
        server.assertExistsHandler = { [weak self] udid, text, timeout in
            guard let self else { throw WDAError.elementNotFound(text) }
            return try await self.wdaController(for: udid).assertExists(text: text, timeoutMs: timeout)
        }
        server.assertNotExistsHandler = { [weak self] udid, text, timeout in
            guard let self else { return }
            try await self.wdaController(for: udid).assertNotExists(text: text, timeoutMs: timeout)
        }
        let ocrCtrl = OCRController()
        let simCtrl = controller
        server.ocrHandler = { [weak self] udid in
            guard let self else { return [] }
            let data: Data
            let device = await self.controller.devices.first { $0.udid == udid }
            if device?.isSimulator == true {
                data = try await simCtrl.screenshot(udid)
            } else {
                data = try await self.wdaController(for: udid).screenshotViaWDA()
            }
            // Scale against the TARGET device's actual logical size, not the
            // currently-selected device's size.
            let size = await self.ocrTargetSize(udid: udid, imageData: data)
            return try await ocrCtrl.recognize(imageData: data, deviceSize: size)
        }
        server.tapTextHandler = { [weak self] udid, text in
            guard let self else { return false }
            let data: Data
            let device = await self.controller.devices.first { $0.udid == udid }
            if device?.isSimulator == true {
                data = try await simCtrl.screenshot(udid)
            } else {
                data = try await self.wdaController(for: udid).screenshotViaWDA()
            }
            let size = await self.ocrTargetSize(udid: udid, imageData: data)
            let elements = try await ocrCtrl.recognize(imageData: data, deviceSize: size)
            guard let match = elements.first(where: { $0.text.localizedCaseInsensitiveContains(text) }) else { return false }
            let cx = match.x + match.width / 2
            let cy = match.y + match.height / 2
            try await self.wdaController(for: udid).tap(x: cx, y: cy)
            return true
        }
        server.findTextHandler = { [weak self] udid, text in
            guard let self else { return nil }
            let data: Data
            let device = await self.controller.devices.first { $0.udid == udid }
            if device?.isSimulator == true {
                data = try await simCtrl.screenshot(udid)
            } else {
                data = try await self.wdaController(for: udid).screenshotViaWDA()
            }
            let size = await self.ocrTargetSize(udid: udid, imageData: data)
            let elements = try await ocrCtrl.recognize(imageData: data, deviceSize: size)
            guard let match = elements.first(where: { $0.text.localizedCaseInsensitiveContains(text) }) else { return nil }
            let cx = match.x + match.width / 2
            let cy = match.y + match.height / 2
            return (x: cx, y: cy, matched: match.text)
        }
        server.openURLHandler = { [weak self] udid, url in
            guard let self else { return }
            try await self.controller.openURL(url, udid: udid)
        }
        server.setLocationHandler = { [weak self] udid, lat, lon in
            guard let self else { return }
            try await self.controller.setLocation(lat: lat, lon: lon, udid: udid)
        }
        server.clearLocationHandler = { [weak self] udid in
            guard let self else { return }
            try await self.controller.clearLocation(udid: udid)
        }
        server.pasteboardSetHandler = { [weak self] udid, text in
            guard let self else { return }
            try await self.controller.pasteboardSet(text, udid: udid)
        }
        server.pasteboardGetHandler = { [weak self] udid in
            guard let self else { return "" }
            return try await self.controller.pasteboardGet(udid: udid)
        }
        server.pushNotificationHandler = { [weak self] udid, bundleId, payload in
            guard let self else { return }
            try await self.controller.pushNotification(udid: udid, bundleId: bundleId, payload: payload)
        }
        server.privacyHandler = { [weak self] udid, action, service, bundleId in
            guard let self else { return }
            try await self.controller.privacy(action: action, service: service, bundleId: bundleId, udid: udid)
        }
        server.setStatusBarHandler = { [weak self] udid, time, batteryState, batteryLevel, wifiBars in
            guard let self else { return }
            try await self.controller.setStatusBar(udid: udid, time: time, batteryState: batteryState, batteryLevel: batteryLevel, wifiBars: wifiBars)
        }
        server.clearStatusBarHandler = { [weak self] udid in
            guard let self else { return }
            try await self.controller.clearStatusBar(udid: udid)
        }
        server.deviceInfoHandler = { [weak self] udid in
            guard let self else { return nil }
            return await self.controller.deviceInfo(udid: udid)
        }
        server.screenSizeHandler = { [weak self] udid in
            guard let self else { throw WDAError.sessionFailed }
            // WDA is authoritative when reachable; fall back to simctl-derived
            // known sizes so simulators always return dimensions.
            if let sz = try? await self.wdaController(for: udid).getScreenSize(),
               sz.width > 0, sz.height > 0 {
                return (sz.width, sz.height)
            }
            let device = await self.controller.devices.first { $0.udid == udid }
            if device?.isSimulator != false,
               let fallback = await self.controller.screenSizeForSimulator(udid: udid),
               fallback.width > 0, fallback.height > 0 {
                return (fallback.width, fallback.height)
            }
            throw WDAError.requestFailed("screen size unavailable")
        }
        server.wdaScreenshotHandler = { [weak self] udid in
            guard let self else { throw CajunError.screenshotFailed }
            return try await self.wdaController(for: udid).screenshotViaWDA()
        }
        server.launchAppHandler = { [weak self] udid, bundleId in
            guard let self else { return }
            let isSimulator = await self.controller.devices.first { $0.udid == udid }?.isSimulator ?? true
            if isSimulator {
                try await self.controller.launchApp(udid, bundleId: bundleId)
            } else {
                try await self.wdaController(for: udid).launchAppViaWDA(bundleId: bundleId)
            }
        }
        server.terminateAppHandler = { [weak self] udid, bundleId in
            guard let self else { return }
            let isSimulator = await self.controller.devices.first { $0.udid == udid }?.isSimulator ?? true
            if isSimulator {
                try await self.controller.terminateApp(udid, bundleId: bundleId)
            } else {
                try await self.wdaController(for: udid).terminateAppViaWDA(bundleId: bundleId)
            }
        }
        server.waitStableScreenshotProvider = { [weak self] udid in
            guard let self else { throw CajunError.screenshotFailed }
            let isSimulator = await self.controller.devices.first { $0.udid == udid }?.isSimulator ?? true
            if isSimulator {
                return try await self.controller.screenshot(udid)
            } else {
                return try await self.wdaController(for: udid).screenshotViaWDA()
            }
        }
        server.screenshotDiffProvider = { [weak self] udid in
            guard let self else { throw CajunError.screenshotFailed }
            let device = await self.controller.devices.first { $0.udid == udid }
            if device?.isSimulator == true {
                return try await simCtrl.screenshot(udid)
            } else {
                return try await self.wdaController(for: udid).screenshotViaWDA()
            }
        }
        server.batteryHandler = { [weak self] udid in
            guard let self else { return ["level": -1, "state": 0] }
            return try await self.wdaController(for: udid).getBatteryInfo()
        }
        server.homeButtonHandler = { [weak self] udid in
            guard let self else { return }
            try await self.wdaController(for: udid).pressKey("home")
        }
        server.dismissKeyboardHandler = { [weak self] udid in
            guard let self else { return }
            try await self.wdaController(for: udid).dismissKeyboard()
        }
        server.keyboardHandler = { [weak self] udid, key in
            guard let self else { return }
            try await self.wdaController(for: udid).pressKeyboardKey(key)
        }
        server.alertHandler = { [weak self] udid, action in
            guard let self else { return }
            let wda = await self.wdaController(for: udid)
            switch action {
            case "accept": try await wda.acceptAlert()
            case "deny": try await wda.denyAlert()
            default: try await wda.dismissAlert()
            }
        }
        server.shakeHandler = { [weak self] udid in
            guard let self else { return }
            try await self.wdaController(for: udid).shake()
        }
        server.statusHandler = { [weak self] in
            guard let self else { return [:] }
            let deviceCount = await self.controller.devices.count
            let bootedCount = await self.controller.devices.filter { $0.isBooted }.count
            let sessionCount = await self.wdaControllers.count
            return [
                "appium_running": await AppiumManager.shared.isRespondingAsync(),
                "devices_total": deviceCount,
                "devices_booted": bootedCount,
                "wda_sessions": sessionCount
            ]
        }
        server.wdaStatusHandler = { [weak self] udid in
            guard let self else { return ["ready": false, "udid": udid] }
            // Check both that a controller exists AND has a cached session ID
            let hasLiveSession = await self.wdaControllers[udid]?.hasSessionId ?? false
            return ["ready": hasLiveSession, "udid": udid]
        }
        server.onRunningChanged = { [weak self] running in
            Task { @MainActor [weak self] in self?.serverRunning = running }
        }
        serverError = nil
        do {
            try server.start()
        } catch {
            serverError = "Failed to start server: \(error.localizedDescription)"
        }
        // serverRunning updated via onRunningChanged when NWListener fires .ready
    }

    func startServer() {
        serverError = nil
        do {
            try server.start()
        } catch {
            serverError = "Failed to start server: \(error.localizedDescription)"
        }
        // serverRunning updated via onRunningChanged callback
    }
    
    func stopServer() {
        server.stop()
        serverRunning = false
        serverError = nil
    }
    
    func selectDevice(_ device: SimDevice) {
        // Keep real device WDA sessions alive across device switches so Appium
        // doesn't reinstall WDA each time the user clicks away and back.
        // Only delete sessions when switching between two real devices.
        if let prev = selectedDevice, prev.udid != device.udid,
           prev.isSimulator || device.isSimulator {
            let prevController = wdaControllers[prev.udid]
            Task { await prevController?.deleteSession() }
            wdaControllers.removeValue(forKey: prev.udid)
        }
        // Cancel any in-flight WDA launch/session task for a previous device
        wdaConnectTask?.cancel()
        wdaConnectTask = nil
        lastWDASessionError = nil
        selectedDevice = device
        wdaError = nil
        // Re-run WDA readiness monitoring for the newly selected device
        startWDAMonitoring(for: device)
        if device.isBooted {
            if device.isSimulator {
                // Simulator: fast simctl screenshot
                poller.screenshotProvider = nil
            } else {
                // Real device: auto-launch WDA then connect via Appium
                let udid = device.udid
                let wda = wdaController(for: udid)
                wdaConnectTask = Task {
                    // Launch WDA on the device (no-op if already running).
                    // Report the error so the UI shows an actionable message
                    // instead of a spinner that spins forever.
                    let wdaBundle = CajunControlConfig.shared.wdaBundleId
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                    p.arguments = ["devicectl", "device", "process", "launch",
                                   "--device", udid, wdaBundle]
                    p.standardOutput = FileHandle.nullDevice
                    let errPipe = Pipe()
                    p.standardError = errPipe
                    do {
                        try p.run()
                    } catch {
                        self.reportWDAError("Failed to launch WDA on the device: \(error.localizedDescription)")
                        return
                    }
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    p.waitUntilExit()
                    if p.terminationStatus != 0 {
                        let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(),
                                            encoding: .utf8) ?? "unknown error"
                        // devicectl reports "already running" when WDA is up —
                        // treat that as success, not a failure.
                        let lower = errMsg.lowercased()
                        if !lower.contains("already running"),
                           !lower.contains("already launched"),
                           !lower.contains("already active") {
                            self.reportWDAError("WDA launch failed on \(device.name): \(errMsg.trimmingCharacters(in: .whitespacesAndNewlines))")
                        }
                    }
                    // Now create the Appium session via WDAController. WDA takes
                    // ~10-20s to come up, so retry until the session is created
                    // or the deadline passes.
                    let deadline = Date().addingTimeInterval(60)
                    var sessionCreated = false
                    while !Task.isCancelled && !sessionCreated {
                        do {
                            if try await wda.ensureSession() != nil {
                                sessionCreated = true
                                break
                            }
                        } catch WDAError.wdaNotInstalled {
                            // WDA not on device — install it automatically then retry
                            await self.autoInstallWDA(udid: udid, deviceName: device.name, wda: wda)
                            return
                        } catch {
                            self.reportWDAError(error.localizedDescription)
                        }
                        if Date() >= deadline { break }
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                }
                poller.screenshotProvider = { try await wda.screenshotViaWDA() }
            }
            poller.startPolling(udid: device.udid)
        } else {
            poller.screenshotProvider = nil
            poller.stopPolling()
        }
    }

    // Monitors WDA readiness for the selected device. For real devices, if WDA
    // hasn't become ready (a session established) within wdaReadyTimeout seconds,
    // surfaces a banner telling the user WDA isn't installed, with a button to
    // copy `cajunctl install-wda`. Simulators and non-booted devices hide the
    // banner, but every real device is monitored so selectedWDAReady reflects
    // the live session state (it drives the main-view placeholder).
    private func startWDAMonitoring(for device: SimDevice) {
        wdaMonitorTask?.cancel()
        wdaInstallBannerVisible = false
        selectedWDAReady = false
        guard !device.isSimulator else { return }
        let wda = wdaController(for: device.udid)
        wdaMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(self.wdaReadyTimeout)
            while !Task.isCancelled {
                // A session becomes cached only after Appium successfully
                // negotiates WDA — i.e. WDA is installed and reachable.
                if await wda.hasSessionId {
                    self.selectedWDAReady = true
                    self.wdaInstallBannerVisible = false
                    self.wdaError = nil
                    return
                }
                if Date() >= deadline {
                    let isBooted = self.controller.devices.first { $0.udid == device.udid }?.isBooted ?? device.isBooted
                    if isBooted {
                        self.wdaInstallBannerVisible = true
                    }
                    // Keep watching: flip the flag / hide the banner if WDA becomes ready later
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        if await wda.hasSessionId {
                            self.selectedWDAReady = true
                            self.wdaInstallBannerVisible = false
                            self.wdaError = nil
                            return
                        }
                    }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // Copies `cajunctl install-wda` to the clipboard so the user can run it.
    // Automatically builds and installs WDA on the device, then reconnects.
    // Called when ensureSession() throws wdaNotInstalled.
    private func autoInstallWDA(udid: String, deviceName: String, wda: WDAController) async {
        let wdaPath = (ProcessInfo.processInfo.environment["HOME"] ?? "") +
            "/.appium/node_modules/appium-xcuitest-driver/node_modules/appium-webdriveragent/WebDriverAgent.xcodeproj"
        guard FileManager.default.fileExists(atPath: wdaPath) else {
            reportWDAError("WebDriverAgent not found at \(wdaPath). Install Appium first.")
            return
        }
        guard let teamId = CajunControlConfig.shared.xcodeTeamId else {
            reportWDAError("No Apple Development team ID. Add your Apple ID in Xcode → Settings → Accounts.")
            return
        }
        wdaError = nil
        wdaInstallBannerVisible = false
        deviceConnectionState = .installingWDA

        // Build WDA
        let derivedData = NSTemporaryDirectory() + "cajun_wda_build"
        let build = Process()
        build.executableURL = URL(fileURLWithPath: "/usr/bin/xcodebuild")
        build.arguments = [
            "-project", wdaPath, "-scheme", "WebDriverAgentRunner",
            "-destination", "id=\(udid)", "-configuration", "Debug",
            "-derivedDataPath", derivedData,
            "DEVELOPMENT_TEAM=\(teamId)", "CODE_SIGN_STYLE=Automatic", "build"
        ]
        build.standardOutput = FileHandle.nullDevice
        build.standardError = FileHandle.nullDevice
        do { try build.run() } catch {
            deviceConnectionState = .idle
            reportWDAError("Failed to start WDA build: \(error.localizedDescription)")
            return
        }
        build.waitUntilExit()
        guard build.terminationStatus == 0 else {
            deviceConnectionState = .idle
            reportWDAError("WDA build failed. Check Xcode signing in Settings → Accounts.")
            return
        }

        // Find the built .app
        guard let app = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: derivedData + "/Build/Products/Debug-iphoneos"),
            includingPropertiesForKeys: nil
        ).first(where: { $0.pathExtension == "app" && !$0.lastPathComponent.contains("PlugIns") }) else {
            deviceConnectionState = .idle
            reportWDAError("WDA built but .app not found.")
            return
        }

        // Write bundle ID to config
        if let bundle = try? String(contentsOf: app.appendingPathComponent("Info.plist"),
                                    encoding: .utf8).components(separatedBy: "CFBundleIdentifier").dropFirst().first?
            .components(separatedBy: "<string>").dropFirst().first?
            .components(separatedBy: "</string>").first {
            let configDir = (ProcessInfo.processInfo.environment["HOME"] ?? "") + "/.cajuncontrol"
            try? FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
            try? "{\"wdaBundleId\":\"\(bundle)\"}".write(toFile: configDir + "/config.json", atomically: true, encoding: .utf8)
        }

        // Install on device
        let install = Process()
        install.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        install.arguments = ["devicectl", "device", "install", "app", "--device", udid, app.path]
        install.standardOutput = FileHandle.nullDevice
        install.standardError = FileHandle.nullDevice
        do { try install.run() } catch {
            deviceConnectionState = .idle
            reportWDAError("Failed to install WDA: \(error.localizedDescription)")
            return
        }
        install.waitUntilExit()
        guard install.terminationStatus == 0 else {
            deviceConnectionState = .idle
            reportWDAError("WDA install failed. Make sure \(deviceName) is unlocked and trusted.")
            return
        }

        deviceConnectionState = .connecting
        // Now launch and connect
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let deadline = Date().addingTimeInterval(60)
        while !Task.isCancelled {
            do {
                if try await wda.ensureSession() != nil { break }
            } catch {
                reportWDAError(error.localizedDescription)
                return
            }
            if Date() >= deadline { break }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    func copyWDAInstallCommand() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString("cajunctl install-wda", forType: .string)
    }

    func dismissWDAInstallBanner() {
        wdaInstallBannerVisible = false
    }

    // Records a WDA launch/connection failure for the selected device. Error
    // messages are deduplicated so repeated retry failures don't clobber the
    // first (most specific) one the user sees.
    func reportWDAError(_ message: String) {
        let formatted = Self.wdaErrorMessage(message)
        guard formatted != lastWDASessionError else { return }
        lastWDASessionError = formatted
        wdaError = formatted
    }

    func dismissWDAError() {
        wdaError = nil
    }

    // Formats a WDA failure for display, always nudging toward the
    // install/repair command so the user knows the recovery path.
    private static func wdaErrorMessage(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = "Run: cajunctl install-wda"
        guard !trimmed.isEmpty else { return hint }
        if trimmed.localizedCaseInsensitiveContains("install-wda") { return trimmed }
        return "\(trimmed)\n\n\(hint)"
    }

    func clearAllSessions() {
        for controller in wdaControllers.values {
            Task { await controller.deleteSession() }
        }
        wdaControllers.removeAll()
    }
}
