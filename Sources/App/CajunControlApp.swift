import SwiftUI
import AppKit

@main
struct CajunControlApp: App {
    init() {
        TunnelHelperClient.register()
        // Kill leftover xcodebuild/WDA only if WDA isn't already responding (quick relaunch
        // after crash should not tear down an established session).
        var wdaAlive = false
        if let url = URL(string: "http://localhost:8100/status") {
            var req = URLRequest(url: url); req.timeoutInterval = 1
            let sema = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: req) { _, r, _ in
                wdaAlive = (r as? HTTPURLResponse)?.statusCode == 200
                sema.signal()
            }.resume()
            sema.wait()
        }
        if !wdaAlive {
            let kill = Process()
            kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            kill.arguments = ["-f", "xcodebuild.*WebDriverAgent"]
            try? kill.run()
        }
    }

    var body: some Scene {
        WindowGroup("CajunControl") {
            ContentView()
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 1000, height: 700)
        .commands {
            CommandGroup(replacing: .help) {
                Button("API Reference") {
                    // /devices returns raw JSON — open the README instead, which
                    // contains the full HTTP API reference.
                    let readmeURL = URL(fileURLWithPath: #filePath)
                        .deletingLastPathComponent()  // Sources/App
                        .deletingLastPathComponent()  // Sources
                        .deletingLastPathComponent()  // repo root
                        .appendingPathComponent("README.md")
                    if FileManager.default.fileExists(atPath: readmeURL.path) {
                        NSWorkspace.shared.open(readmeURL)
                    }
                }
            }
        }
    }
}
