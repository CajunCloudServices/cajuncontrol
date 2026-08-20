import SwiftUI
import AppKit

@main
struct CajunControlApp: App {
    init() {
        TunnelHelperClient.register()
        // Kill any leftover xcodebuild/WDA processes from previous sessions
        // so port 8100 is free when Appium tries to use it.
        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        kill.arguments = ["-f", "xcodebuild.*WebDriverAgent"]
        try? kill.run()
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
