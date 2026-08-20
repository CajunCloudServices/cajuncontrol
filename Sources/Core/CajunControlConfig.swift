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

    // Extracts the Apple Developer TEAM ID (e.g. JC8F4BYH2N) from the first
    // Apple Development signing certificate in the keychain.
    // Strategy: export the cert as PEM, parse the OU= field from the subject —
    // that field IS the team ID, distinct from the cert's unique identifier which
    // also appears in parentheses on the `security find-identity` output line.
    private static func detectTeamId() -> String? {
        // Step 1: export the first Apple Development cert as PEM
        let exportProc = Process()
        exportProc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        exportProc.arguments = ["find-certificate", "-c", "Apple Development", "-p"]
        let exportPipe = Pipe()
        exportProc.standardOutput = exportPipe
        exportProc.standardError = Pipe()
        try? exportProc.run(); exportProc.waitUntilExit()
        let pemData = exportPipe.fileHandleForReading.readDataToEndOfFile()
        guard !pemData.isEmpty else { return nil }

        // Step 2: parse OU= from the subject via openssl
        let opensslProc = Process()
        opensslProc.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        opensslProc.arguments = ["x509", "-noout", "-subject"]
        let inPipe = Pipe()
        let outPipe = Pipe()
        opensslProc.standardInput = inPipe
        opensslProc.standardOutput = outPipe
        opensslProc.standardError = Pipe()
        try? opensslProc.run()
        inPipe.fileHandleForWriting.write(pemData)
        inPipe.fileHandleForWriting.closeFile()
        opensslProc.waitUntilExit()
        let subject = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

        // subject looks like: subject= /UID=.../CN=Apple Development.../OU=JC8F4BYH2N/O=.../C=US
        let regex = try? NSRegularExpression(pattern: #"OU=([A-Z0-9]{10})"#)
        let ns = subject as NSString
        guard let m = regex?.firstMatch(in: subject, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        return ns.substring(with: m.range(at: 1))
    }
}
