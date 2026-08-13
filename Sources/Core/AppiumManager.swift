import Foundation

// Manages the Appium server process lifecycle.
// If Appium isn't running when CajunControl starts, we start it automatically.
final class AppiumManager: Sendable {
    static let shared = AppiumManager()
    private let port = 4723

    func ensureRunning() async {
        guard !(await isRespondingAsync()) else { return }
        startProcess()
        // Wait up to 10s for Appium to come up
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if await isRespondingAsync() { return }
        }
    }

    // Async version — safe from cooperative thread pool (no semaphore blocking)
    func isRespondingAsync() async -> Bool {
        var request = URLRequest(url: URL(string: "http://localhost:\(port)/status")!)
        request.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: request)).flatMap {
            ($0.1 as? HTTPURLResponse)?.statusCode == 200 ? true : nil
        } ?? false
    }

    // Sync wrapper for legacy call sites — only safe from non-async contexts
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
        // Search common install locations including nvm/volta/asdf managed paths
        let appiumPaths = [
            "/opt/homebrew/bin/appium",
            "/usr/local/bin/appium",
            "\(ProcessInfo.processInfo.environment["HOME"] ?? "")/Library/Application Support/nvm/current/bin/appium",
            "\(ProcessInfo.processInfo.environment["HOME"] ?? "")/.volta/bin/appium",
            "\(ProcessInfo.processInfo.environment["HOME"] ?? "")/.asdf/shims/appium"
        ]
        guard let appiumPath = appiumPaths.first(where: { FileManager.default.fileExists(atPath: $0) }) else {
            // Appium not found at known paths — user will get a helpful error when WDA session fails
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: appiumPath)
        proc.arguments = ["--port", "\(port)", "--log", "/tmp/cajuncontrol-appium.log", "--log-level", "error"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }
}
