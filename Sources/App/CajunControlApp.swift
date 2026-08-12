import SwiftUI
import AppKit
import ApplicationServices

@main
struct CajunControlApp: App {
    var body: some Scene {
        WindowGroup("CajunControl") {
            ContentView()
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 1000, height: 700)
        .commands {
            CommandGroup(replacing: .help) {
                Button("API Reference") {
                    NSWorkspace.shared.open(URL(string: "http://localhost:7070/devices")!)
                }
            }
        }
    }
}
