import Foundation

// Manages the Appium server process lifecycle.
// If Appium isn't running when CajunControl starts, we start it automatically.
final class AppiumManager: Sendable {
    static let shared = AppiumManager()
    private let port = 4723
    
    // Check if Appium is responsive; if not, start it.
    func ensureRunning() async {
        guard !isResponding() else { return }
        startProcess()
        // Wait up to 10s for it to respond
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if isResponding() { return }
        }
    }
    
    // Whether Appium is currently serving requests on the default port.
    func isResponding() -> Bool {
        var request = URLRequest(url: URL(string: "http://localhost:\(port)/status")!)
        request.timeoutInterval = 1
        var responding = false
        let sema = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, resp, _ in
            responding = (resp as? HTTPURLResponse)?.statusCode == 200
            sema.signal()
        }.resume()
        sema.wait()
        return responding
    }
    
    private func startProcess() {
        // Find appium on PATH
        let appiumPaths = ["/opt/homebrew/bin/appium", "/usr/local/bin/appium"]
        guard let appiumPath = appiumPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: appiumPath)
        proc.arguments = ["--port", "\(port)", "--log", "/tmp/cajuncontrol-appium.log", "--log-level", "error"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        // Don't track the process — it's a background service that should outlive us
    }
}
