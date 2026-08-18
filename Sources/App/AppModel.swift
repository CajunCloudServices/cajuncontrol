import SwiftUI
import Observation

// Single observed source of truth for the device overlay. Views switch on this
// to show the right overlay: idle/connecting spinner, "Installing WebDriverAgent…"
// overlay while WDA launches, an actionable install banner when it never becomes
// ready, a specific error panel, or the live screen once ready.
enum DeviceConnectionState: Equatable {
    case idle
    case connecting
    case installingWDA
    case needsInstall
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
    // Current step shown while WDA is being built/installed in-app (drives the
    // .installingWDA panel).
    var wdaInstallProgress: String?
    // In-flight Task that drives the ENTIRE WDA connection flow for the
    // selected real device: launch WDA, create the Appium session, retry while
    // WDA boots, and transition deviceConnectionState (ready / needs-install /
    // failed). Views never drive the flow — they only render this state. Stored
    // so it can be cancelled on device switch.
    private var wdaConnectTask: Task<Void, Never>?
    // In-flight in-app WDA build+install (xcodebuild can take minutes). Distinct
    // from wdaConnectTask so the UI can show progress and cancel cleanly.
    private var wdaInstallTask: Task<Void, Never>?
    private var lastWDASessionError: String?
    // Budget for a real device to establish a WDA session. If no session lands
    // within this, surface the in-app install path instead of a forever spinner.
    private let wdaReadyTimeout: TimeInterval = 30
    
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
                self.lastWDASessionError = nil
                self.deviceConnectionState = .ready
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
        // Clean up previous device's WDA session
        if let prev = selectedDevice, prev.udid != device.udid {
            let prevController = wdaControllers[prev.udid]
            Task { await prevController?.deleteSession() }
            wdaControllers.removeValue(forKey: prev.udid)
        }
        // Cancel any in-flight WDA launch/session/install task from a previous device
        wdaConnectTask?.cancel()
        wdaConnectTask = nil
        wdaInstallTask?.cancel()
        wdaInstallTask = nil
        wdaInstallProgress = nil
        lastWDASessionError = nil
        selectedDevice = device
        // Reset the connection state. Non-booted devices stay idle (the view
        // shows the boot prompt); booted ones show the connecting spinner while
        // the session is negotiated (real devices start WDA automatically).
        deviceConnectionState = device.isBooted ? .connecting : .idle
        if device.isBooted {
            if device.isSimulator {
                // Simulator: fast simctl screenshot
                poller.screenshotProvider = nil
            } else {
                // Real device: ONE Task in AppModel drives the entire flow —
                // launch WDA, negotiate the Appium session, monitor readiness,
                // and transition deviceConnectionState (ready / needs-install /
                // failed). The view only renders that state; it never drives
                // the flow itself.
                startWDAConnectFlow(for: device)
                let wda = wdaController(for: device.udid)
                poller.screenshotProvider = { try await wda.screenshotViaWDA() }
            }
            poller.startPolling(udid: device.udid)
        } else {
            poller.screenshotProvider = nil
            poller.stopPolling()
        }
    }

    // The ONE Task that drives the entire real-device WDA connection flow:
    // launch WDA on the device, negotiate the Appium session (retrying while
    // WDA boots), and transition deviceConnectionState to `.ready` once a
    // session lands, `.failed` on a specific error, or `.needsInstall` when no
    // session arrives within wdaReadyTimeout (surfacing the in-app install
    // path). Keeps watching past the deadline so a late session still flips the
    // state to `.ready`. Views never drive this — they only render
    // deviceConnectionState.
    private func runWDAConnectFlow(device: SimDevice, wda: WDAController) async {
        // Launch WDA on the device (no-op if already running). Report the error
        // so the UI shows an actionable message instead of a spinner that spins
        // forever.
        let wdaBundle = CajunControlConfig.shared.wdaBundleId
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["devicectl", "device", "process", "launch",
                       "--device", device.udid, wdaBundle]
        p.standardOutput = FileHandle.nullDevice
        let errPipe = Pipe()
        p.standardError = errPipe
        do {
            try p.run()
        } catch {
            reportWDAError("Failed to launch WDA on the device: \(error.localizedDescription)")
            return
        }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            let errMsg = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(),
                                encoding: .utf8) ?? "unknown error"
            // devicectl reports "already running" when WDA is up — treat that
            // as success, not a failure.
            let lower = errMsg.lowercased()
            if !lower.contains("already running"),
               !lower.contains("already launched"),
               !lower.contains("already active") {
                reportWDAError("WDA launch failed on \(device.name): \(errMsg.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }
        // Negotiate the Appium session, retrying while WDA comes up (~10-20s).
        // After wdaReadyTimeout with no session, surface the in-app install path
        // (unless a specific error is already on screen) but keep watching so a
        // late session still flips the state to `.ready`.
        let deadline = Date().addingTimeInterval(wdaReadyTimeout)
        var installPromptShown = false
        while !Task.isCancelled {
            // A session becomes cached only after Appium successfully negotiates
            // WDA — i.e. WDA is installed and reachable.
            if await wda.hasSessionId {
                deviceConnectionState = .ready
                return
            }
            do {
                if try await wda.ensureSession() != nil {
                    deviceConnectionState = .ready
                    return
                }
            } catch {
                reportWDAError(error.localizedDescription)
            }
            if !installPromptShown, Date() >= deadline {
                installPromptShown = true
                let isBooted = controller.devices.first { $0.udid == device.udid }?.isBooted ?? device.isBooted
                // A specific connection error is already on screen — don't
                // demote it to the generic "needs install" prompt.
                if isBooted, case .failed = deviceConnectionState {
                    // keep the specific error
                } else if isBooted, wdaInstallTask == nil {
                    // The connect window is over — surface the actionable
                    // in-app install path instead of a forever spinner.
                    deviceConnectionState = .needsInstall
                }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    // Builds and installs WDA on the selected device entirely in-app, then
    // reconnects so the live feed comes up — the user never touches a terminal.
    // This is a distinct user-triggered Task (the install can take minutes); the
    // connect flow itself is still driven solely by wdaConnectTask, which is
    // paused for the duration of the install and restarted once it finishes.
    func installWDA() {
        guard let device = selectedDevice, device.isBooted else { return }
        guard wdaInstallTask == nil else { return }
        // Stop the connect loop while WDA is being built — it can't succeed
        // mid-install and would otherwise hammer Appium every second.
        wdaConnectTask?.cancel()
        wdaConnectTask = nil
        deviceConnectionState = .installingWDA
        wdaInstallProgress = WDAInstallPhase.preparing.displayText
        wdaInstallTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await WDAInstaller.install(
                    udid: device.udid,
                    isSimulator: device.isSimulator,
                    teamId: CajunControlConfig.resolveTeamId()
                ) { [weak self] phase in
                    Task { @MainActor [weak self] in
                        self?.wdaInstallProgress = phase.displayText
                    }
                }
                self.wdaInstallTask = nil
                self.wdaInstallProgress = nil
                // Install succeeded — reconnect so WDA launches and the feed comes up.
                if let current = self.selectedDevice, current.udid == device.udid {
                    self.selectDevice(current)
                }
            } catch {
                self.wdaInstallTask = nil
                self.wdaInstallProgress = nil
                self.reportWDAError("WDA install failed: \(error.localizedDescription)")
                // Resume the connect flow so it keeps trying — the install may
                // have partially succeeded (e.g. signed but not installed).
                if let current = self.selectedDevice, current.udid == device.udid {
                    self.startWDAConnectFlow(for: current)
                }
            }
        }
    }

    // Starts the single Task that drives the entire real-device WDA connect
    // flow for the selected device. Cancels any previous flow task first.
    private func startWDAConnectFlow(for device: SimDevice) {
        guard !device.isSimulator else { return }
        let udid = device.udid
        let wda = wdaController(for: udid)
        wdaConnectTask?.cancel()
        wdaConnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runWDAConnectFlow(device: device, wda: wda)
        }
    }

    // Dismisses the "WDA not installed" prompt and goes back to connecting —
    // the connect task may still be retrying and the monitor keeps watching.
    func dismissWDAInstallBanner() {
        guard case .needsInstall = deviceConnectionState else { return }
        deviceConnectionState = .connecting
    }

    // Records a WDA launch/connection failure for the selected device. Error
    // messages are deduplicated so repeated retry failures don't clobber the
    // first (most specific) one the user sees.
    func reportWDAError(_ message: String) {
        // Suppress errors while an explicit install runs — the poller and connect
        // loop are expected to fail until WDA is on the device.
        if wdaInstallTask != nil { return }
        if case .installingWDA = deviceConnectionState { return }
        if deviceConnectionState == .needsInstall { return }
        let formatted = Self.wdaErrorMessage(message)
        guard formatted != lastWDASessionError else { return }
        lastWDASessionError = formatted
        deviceConnectionState = .failed(formatted)
    }

    func dismissWDAError() {
        guard case .failed = deviceConnectionState else { return }
        // Back to connecting — the WDA connect task may still be retrying and
        // the readiness monitor keeps watching for a session.
        deviceConnectionState = .connecting
    }

    // Formats a WDA failure for display. No terminal commands — the in-app
    // Install WDA button is the recovery path.
    private static func wdaErrorMessage(_ message: String) -> String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func clearAllSessions() {
        for controller in wdaControllers.values {
            Task { await controller.deleteSession() }
        }
        wdaControllers.removeAll()
    }
}
