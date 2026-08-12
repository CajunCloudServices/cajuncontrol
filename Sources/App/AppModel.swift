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
