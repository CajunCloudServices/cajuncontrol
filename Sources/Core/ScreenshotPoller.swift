import SwiftUI
import AppKit

@MainActor
final class ScreenshotPoller: ObservableObject {
    @Published var currentImage: Image?
    @Published var deviceSize: CGSize = CGSize(width: 393, height: 852) // iPhone 16 Pro default
    
    private var pollingTask: Task<Void, Never>?
    private let controller: SimulatorController
    
    init(controller: SimulatorController) {
        self.controller = controller
    }
    
    func startPolling(udid: String) {
        pollingTask?.cancel()
        pollingTask = Task {
            while !Task.isCancelled {
                do {
                    let data = try await controller.screenshot(udid)
                    if let nsImg = NSImage(data: data) {
                        // Update device size from actual screenshot dimensions
                        let rep = nsImg.representations.first
                        let w = rep?.pixelsWide ?? Int(nsImg.size.width)
                        let h = rep?.pixelsHigh ?? Int(nsImg.size.height)
                        if w > 0 && h > 0 {
                            // Logical size (halve for @2x/3x)
                            let scale: CGFloat = w > 1200 ? 3 : (w > 800 ? 2 : 1)
                            self.deviceSize = CGSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale)
                        }
                        self.currentImage = Image(nsImage: nsImg)
                    }
                } catch {}
                try? await Task.sleep(nanoseconds: 300_000_000) // 300ms
            }
        }
    }
    
    func stopPolling() {
        pollingTask?.cancel()
        pollingTask = nil
        currentImage = nil
        deviceSize = CGSize(width: 393, height: 852)  // reset to default
    }
}
