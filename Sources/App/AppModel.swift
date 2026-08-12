import SwiftUI
import Observation
import ApplicationServices

@Observable @MainActor final class AppModel {
    var controller = SimulatorController()
    @ObservationIgnored lazy var poller: ScreenshotPoller = ScreenshotPoller(controller: controller)
    var injector = TouchInjector()
    var server = LocalHTTPServer()
    var selectedDevice: SimDevice?
    var serverRunning = false
    
    func start() async {
        await controller.refresh()
        if !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(opts)
        }
        server.simulatorController = controller
        server.touchInjector = injector
        server.screenshotPoller = poller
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
        selectedDevice = device
        if device.isBooted {
            poller.startPolling(udid: device.udid)
        } else {
            poller.stopPolling()
        }
    }
}
