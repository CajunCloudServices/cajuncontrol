import Foundation

// User config — read from ~/.cajuncontrol/config.json at startup
// Auto-detects Apple Developer team ID from keychain if not configured
final class CajunControlConfig: @unchecked Sendable {
    static let shared = CajunControlConfig()

    let xcodeTeamId: String?
    let wdaBundleId: String

    private init() {
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cajuncontrol/config.json")

        if let data = try? Data(contentsOf: configURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: String],
           let tid = json["xcodeTeamId"], !tid.isEmpty {
            xcodeTeamId = tid
            wdaBundleId = json["wdaBundleId"] ?? "com.cajuncontrol.wda.\(tid.lowercased())"
        } else {
            // Auto-detect from keychain: find first Apple Development cert's team ID
            let detected = CajunControlConfig.detectTeamId()
            xcodeTeamId = detected
            wdaBundleId = detected.map { "com.cajuncontrol.wda.\($0.lowercased())" }
                       ?? "com.cajuncontrol.wda"
        }
    }

    private static func detectTeamId() -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["find-identity", "-v", "-p", "codesigning"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try? proc.run(); proc.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let regex = try? NSRegularExpression(pattern: #"\(([A-Z0-9]{10})\)"#)
        let ns = output as NSString
        guard let m = regex?.firstMatch(in: output, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}
