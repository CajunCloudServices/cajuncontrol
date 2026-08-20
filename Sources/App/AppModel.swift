import SwiftUI
import AppKit
import Observation
import ServiceManagement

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
    var wdaControllers: [String: WDAController] = [:]
    var wdaInstallBannerVisible = false  // kept for ScreenView compat; always false now
    var selectedWDAReady = false
    var wdaError: String?
    // Human-readable status shown while connecting / installing WDA
    var wdaStatusMessage: String?
    // One-time dep-check error (Node not found, etc.)
    var setupError: String?
    private var wdaMonitorTask: Task<Void, Never>?
    private var wdaConnectTask: Task<Void, Never>?
    private var lastWDASessionError: String?
    private let wdaReadyTimeout: TimeInterval = 180  // includes WDA install time
    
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
        // Install Node/Appium/driver if missing, then start Appium
        if let err = await AppiumManager.shared.ensureDependenciesOnce() {
            setupError = err
        }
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
            let teamId = CajunControlConfig.shared.xcodeTeamId ?? "NONE"
            let wdaErr = await MainActor.run { self.wdaError ?? "none" }
            let wdaStatus = await MainActor.run { self.wdaStatusMessage ?? "none" }
            return [
                "appium_running": await AppiumManager.shared.isRespondingAsync(),
                "devices_total": deviceCount,
                "devices_booted": bootedCount,
                "wda_sessions": sessionCount,
                "xcodeTeamId": teamId,
                "wdaError": wdaErr,
                "wdaStatus": wdaStatus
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
        // Real devices always report "Shutdown" state via simctl even when on/connected.
        // Treat any real device as booted; simulators must be explicitly booted.
        let effectivelyBooted = device.isBooted || !device.isSimulator
        if effectivelyBooted {
            if device.isSimulator {
                // Simulator: fast simctl screenshot
                poller.screenshotProvider = nil
            } else {
                // Real device: connect via Appium — the driver owns the WDA launch.
                let udid = device.udid
                let wda = wdaController(for: udid)
                wdaConnectTask = Task {
                    do {
                        self.wdaStatusMessage = "Connecting to \(device.name)… (may request admin password once)"
                        _ = try await wda.ensureSession()
                        self.wdaStatusMessage = nil
                    } catch WDAError.wdaNotInstalled {
                        // WDA not installed — build and install it, then retry
                        await self.autoInstallAndConnect(device: device, wda: wda)
                    } catch {
                        self.wdaStatusMessage = nil
                        self.reportWDAError(error.localizedDescription)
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

    // Builds + installs WDA on the device automatically, then retries the session.
    // Called when ensureSession() throws wdaNotInstalled.
    private func autoInstallAndConnect(device: SimDevice, wda: WDAController) async {
        guard let teamId = CajunControlConfig.shared.xcodeTeamId else {
            reportWDAError("Apple Developer team ID not found. Run `cajunctl install-wda` once to configure.")
            return
        }
        wdaStatusMessage = "Installing WebDriverAgent on \(device.name)… (first time only)"
        if let err = await AppiumManager.shared.installWDA(udid: device.udid, teamId: teamId) {
            wdaStatusMessage = nil
            reportWDAError(err)
            return
        }
        // WDA is installed — start xcodebuild test-without-building to boot its HTTP server
        WDAController.launchWDAForUDID(udid: device.udid, teamId: teamId)
        wdaStatusMessage = "Starting WebDriverAgent on \(device.name)… (~60s)"
        // Wait for WDA HTTP server to come up via tunnel, then connect
        var waited = 0
        while waited < 120 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            waited += 2
            if Task.isCancelled { wdaStatusMessage = nil; return }
            do {
                _ = try await wda.ensureSession()
                wdaStatusMessage = nil
                return
            } catch WDAError.wdaNotInstalled {
                break  // still not installed somehow
            } catch {
                continue  // tunnel/WDA not ready yet, keep waiting
            }
        }
        wdaStatusMessage = nil
        reportWDAError("Could not connect after \(waited)s. Check your iPhone is unlocked and try again.")
    }

    // Helper not approved yet — wait for deps, install WDA (doesn't need the tunnel),
    // open System Settings, then keep retrying the session until the helper is approved.
    private func autoInstallThenPromptHelper(device: SimDevice, wda: WDAController) async {
        guard let teamId = CajunControlConfig.shared.xcodeTeamId else {
            SMAppService.openSystemSettingsLoginItems()
            reportWDAError("Allow CajunControl in System Settings → Login Items, then click the device again.")
            return
        }
        // Wait for Appium + WDA source to be ready before trying to build
        wdaStatusMessage = "Setting up… (first time only, may take a minute)"
        _ = await AppiumManager.shared.ensureDependenciesOnce()
        await AppiumManager.shared.ensureRunning()

        wdaStatusMessage = "Installing WebDriverAgent on \(device.name)… (~2 min, once)"
        if let err = await AppiumManager.shared.installWDA(udid: device.udid, teamId: teamId) {
            wdaStatusMessage = nil
            reportWDAError(err)
            return
        }
        // WDA installed — open System Settings for helper approval, then keep retrying
        SMAppService.openSystemSettingsLoginItems()
        wdaStatusMessage = "Approve CajunControl in System Settings → Login Items, then connection will start automatically."
        // Poll until helper is approved and session connects
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard TunnelHelperClient.isInstalled else { continue }
            wdaStatusMessage = "Connecting to \(device.name)…"
            do {
                _ = try await wda.ensureSession()
                wdaStatusMessage = nil
                return
            } catch { continue }
        }
        wdaStatusMessage = nil
    }

    func dismissWDAInstallBanner() { wdaInstallBannerVisible = false }

    // Records a WDA launch/connection failure for the selected device. Error
    // messages are deduplicated so repeated retry failures don't clobber the
    // first (most specific) one the user sees.
    func reportWDAError(_ message: String) {
        // A missing WDA surfaces the same canonical, actionable message from
        // every code path (connect loop, screenshot poller) instead of a raw
        // Appium error string.
        // "not installed" is now handled automatically — never surface it as a user error
        guard !WDAController.isWDAInstallMissing(message) else { return }
        let effective = Self.wdaErrorMessage(message)
        guard effective != lastWDASessionError else { return }
        lastWDASessionError = effective
        wdaError = effective
    }

    func dismissWDAError() {
        wdaError = nil
    }

    // Canonical message for the one WDA failure that can't be retried away:
    // WebDriverAgent isn't installed on the device. Session creation is
    // deterministic in this state, so it's never retried — the only fix is
    // provisioning WDA once (the "Copy install command" button in the UI).
    static let wdaNotInstalledMessage = WDAErrorMessage.format("WebDriverAgent not installed")

    // Formats a WDA failure for display as a clear, self-contained in-app
    // message with the concrete reason and the next step — never a terminal
    // command. The in-app install/copy button is the recovery path.
    private static func wdaErrorMessage(_ message: String) -> String {
        WDAErrorMessage.format(message)
    }

    func clearAllSessions() {
        for controller in wdaControllers.values {
            Task { await controller.deleteSession() }
        }
        wdaControllers.removeAll()
    }
}
