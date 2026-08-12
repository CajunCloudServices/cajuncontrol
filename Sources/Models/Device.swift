import Foundation

struct SimDevice: Identifiable, Sendable, Codable {
    let udid: String
    let name: String
    let state: String       // "Booted", "Shutdown", etc.
    let runtime: String     // e.g. "com.apple.CoreSimulator.SimRuntime.iOS-17-4"
    let isSimulator: Bool   // true for xcrun simctl devices, false for real USB devices
    
    var id: String { udid }
    var isBooted: Bool { state == "Booted" }
    
    var osVersion: String {
        if !isSimulator {
            // For real devices, runtime already contains the OS string like "iOS 26.6"
            return runtime
        }
        return runtime
            .replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.iOS-", with: "iOS ")
            .replacingOccurrences(of: "-", with: ".")
    }
}

struct InstalledApp: Identifiable, Sendable, Codable {
    let bundleId: String
    let name: String
    var id: String { bundleId }
}
