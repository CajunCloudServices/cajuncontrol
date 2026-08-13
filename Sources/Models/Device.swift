import Foundation

struct SimDevice: Identifiable, Sendable, Codable {
    let udid: String
    let name: String
    let state: String
    let runtime: String
    let isSimulator: Bool
    // Stored so it appears in Codable JSON output (computed properties are excluded)
    let osVersion: String

    var id: String { udid }
    var isBooted: Bool { state == "Booted" }

    init(udid: String, name: String, state: String, runtime: String, isSimulator: Bool) {
        self.udid = udid
        self.name = name
        self.state = state
        self.runtime = runtime
        self.isSimulator = isSimulator
        if !isSimulator {
            self.osVersion = runtime // "iOS 26.6"
        } else {
            self.osVersion = runtime
                .replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.iOS-", with: "iOS ")
                .replacingOccurrences(of: "-", with: ".")
        }
    }
}

struct InstalledApp: Identifiable, Sendable, Codable {
    let bundleId: String
    let name: String
    var id: String { bundleId }
}
