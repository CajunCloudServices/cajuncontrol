import SwiftUI
import AppKit

@MainActor
final class ScreenshotPoller: ObservableObject {
    @Published var currentImage: Image?
    @Published var deviceSize: CGSize = CGSize(width: 393, height: 852)

    private var pollingTask: Task<Void, Never>?
    private let controller: SimulatorController
    // Override provider for real devices (e.g. WDA-based screenshot)
    var screenshotProvider: (@Sendable () async throws -> Data)? = nil

    init(controller: SimulatorController) {
        self.controller = controller
    }

    func startPolling(udid: String) {
        pollingTask?.cancel()
        let simCtrl = controller
        // Capture provider at start time so changes mid-poll don't race
        let provider = screenshotProvider
        pollingTask = Task {
            while !Task.isCancelled {
                do {
                    let data: Data
                    if let p = provider {
                        data = try await p()
                    } else {
                        data = try await simCtrl.screenshot(udid)
                    }
                    // Guard against cancelled task writing stale frame from a switched-away device
                    guard !Task.isCancelled else { break }
                    // Skip a single bad frame instead of killing the poll loop
                    guard let nsImg = NSImage(data: data) else { continue }
                    let rep = nsImg.representations.first
                    let w = rep?.pixelsWide ?? Int(nsImg.size.width)
                    let h = rep?.pixelsHigh ?? Int(nsImg.size.height)
                    if w > 0 && h > 0 {
                        let scale: CGFloat = w > 1100 ? 3 : (w > 800 ? 2 : 1)
                        self.deviceSize = CGSize(width: CGFloat(w) / scale, height: CGFloat(h) / scale)
                    }
                    self.currentImage = Image(nsImage: nsImg)
                } catch {}
                // Real devices are slower — poll at 500ms to avoid overwhelming WDA
                let interval: UInt64 = provider != nil ? 500_000_000 : 300_000_000
                try? await Task.sleep(nanoseconds: interval)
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
