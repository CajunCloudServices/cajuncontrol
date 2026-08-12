import SwiftUI
import Observation

@Observable @MainActor final class AppModel {
    var controller = SimulatorController()
    @ObservationIgnored lazy var poller: ScreenshotPoller = ScreenshotPoller(controller: controller)
    var server = LocalHTTPServer()
    var selectedDevice: SimDevice?
    var serverRunning = false
    // WDAController is created per device when selected
    var wdaControllers: [String: WDAController] = [:]
    
    func wdaController(for udid: String) -> WDAController {
        if let c = wdaControllers[udid] { return c }
        let c = WDAController(udid: udid)
        wdaControllers[udid] = c
        return c
    }
    
    func start() async {
        await controller.refresh()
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
            guard let self else { return "" }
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
        server.assertExistsHandler = { [weak self] udid, text, timeout in
            guard let self else { throw WDAError.elementNotFound(text) }
            return try await self.wdaController(for: udid).assertExists(text: text, timeoutMs: timeout)
        }
        server.assertNotExistsHandler = { [weak self] udid, text, timeout in
            guard let self else { return }
            try await self.wdaController(for: udid).assertNotExists(text: text, timeoutMs: timeout)
        }
        let ocrCtrl = OCRController()
        server.ocrHandler = { [weak self] udid in
            guard let self, let ctrl = self.server.simulatorController else { return [] }
            let data = try await ctrl.screenshot(udid)
            // Use device size from poller or default
            return try await ocrCtrl.recognize(imageData: data, deviceWidth: 402, deviceHeight: 874)
        }
        server.tapTextHandler = { [weak self] udid, text in
            guard let self, let ctrl = self.server.simulatorController else { return false }
            let data = try await ctrl.screenshot(udid)
            let elements = try await ocrCtrl.recognize(imageData: data, deviceWidth: 402, deviceHeight: 874)
            guard let match = elements.first(where: { $0.text.localizedCaseInsensitiveContains(text) }) else { return false }
            let cx = match.x + match.width / 2
            let cy = match.y + match.height / 2
            try await self.wdaController(for: udid).tap(x: cx, y: cy)
            return true
        }
        try? server.start()
        serverRunning = server.isRunning
    }
    
    func startServer() {
        try? server.start()
        serverRunning = server.isRunning
    }
    
    func stopServer() {
        server.stop()
        serverRunning = false
    }
    
    func selectDevice(_ device: SimDevice) {
        // Clean up previous device's WDA session
        if let prev = selectedDevice, prev.udid != device.udid {
            let prevController = wdaControllers[prev.udid]
            Task { await prevController?.deleteSession() }
        }
        selectedDevice = device
        if device.isBooted {
            poller.startPolling(udid: device.udid)
        } else {
            poller.stopPolling()
        }
    }
}
