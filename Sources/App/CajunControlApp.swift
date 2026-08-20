import SwiftUI
import AppKit

@main
struct CajunControlApp: App {
    init() {
        // Register the privileged helper at launch so tunnel creation requires no sudo.
        // First run opens System Settings → Login Items for one-time user approval.
        TunnelHelperClient.register()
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
