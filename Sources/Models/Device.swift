import Foundation

struct SimDevice: Identifiable, Sendable, Codable {
    let udid: String
    let name: String
    let state: String       // "Booted", "Shutdown", etc.
    let runtime: String     // e.g. "com.apple.CoreSimulator.SimRuntime.iOS-17-4"
    
    var id: String { udid }
    var isBooted: Bool { state == "Booted" }
    
    var osVersion: String {
        runtime
            .replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.iOS-", with: "iOS ")
            .replacingOccurrences(of: "-", with: ".")
    }
}

struct InstalledApp: Identifiable, Sendable, Codable {
    let bundleId: String
    let name: String
    var id: String { bundleId }
}
