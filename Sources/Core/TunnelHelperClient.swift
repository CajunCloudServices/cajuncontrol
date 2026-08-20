import Foundation
import ServiceManagement

// Manages the RemoteXPC tunnel for real iPhone connections on iOS 17+.
// Uses the standard macOS admin password dialog (one-time per tunnel) to run
// the tunnel-creation command as root. No SMAppService, no helper daemon.
enum TunnelHelperClient {
    private static let tunnelRegistryPort = 43000
    nonisolated(unsafe) private static var tunnelProcesses: [String: Process] = [:]
    private static let lock = NSLock()

    // MARK: - Registration (no-op — we don't use SMAppService)
    static func register() {
        // No-op: we use osascript for admin auth instead of SMAppService daemon
    }

    static var isInstalled: Bool { false }  // always use osascript path

    // MARK: - Tunnel management

    // Check if tunnel registry is responding for this device
    static func tunnelIsLive(udid: String) async -> Bool {
        guard let url = URL(string: "http://localhost:\(tunnelRegistryPort)/remotexpc/tunnels/\(udid)") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["status"] as? String == "OK" else { return false }
        return true
    }

    // Returns the device's IPv6 address from tunnel registry, nil if not running
    static func resolveIPv6(udid: String) async -> String? {
        guard let url = URL(string: "http://localhost:\(tunnelRegistryPort)/remotexpc/tunnels/\(udid)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let addr = json["address"] as? String else { return nil }
        return addr
    }

    // Start the RemoteXPC tunnel using osascript to get admin privileges.
    // Shows the standard macOS "CajunControl wants to make changes" dialog once.
    static func startTunnel(udid: String) async throws {
        // Already running?
        if await tunnelIsLive(udid: udid) { return }

        guard let node = findNode() else { throw HelperError.nodeNotFound }
        guard let script = findRegistryScript() else { throw HelperError.scriptNotFound }

        // Build the command to run as root
        let cmd = """
        \(node) '\(script)' start-registry --port \(tunnelRegistryPort) > /tmp/cajun-registry.log 2>&1 &
        sleep 2
        \(node) '\(script)' create-tunnel --udid \(udid) --registryPort \(tunnelRegistryPort) > /tmp/cajun-tunnel-\(udid.prefix(8)).log 2>&1 &
        echo done
        """

        // Use osascript to show standard macOS admin auth dialog
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", "do shell script \"\(cmd.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global().async {
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                    if proc.terminationStatus == 0 {
                        cont.resume()
                    } else {
                        cont.resume(throwing: HelperError.tunnelFailed(out.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Path resolution

    static func findNode() -> String? {
        let bundled = NSHomeDirectory() + "/.cajuncontrol/bin/node"
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        let home = NSHomeDirectory()
        let candidates = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "\(home)/.volta/bin/node"]
        if let ver = try? String(contentsOfFile: "\(home)/.nvm/alias/default", encoding: .utf8)
                                .trimmingCharacters(in: .whitespacesAndNewlines) {
            let p = "\(home)/.nvm/versions/node/\(ver)/bin/node"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) { return p }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-lc", "which node"]
        let pipe = Pipe(); proc.standardOutput = pipe; proc.standardError = Pipe()
        try? proc.run(); proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return out.isEmpty ? nil : (FileManager.default.isExecutableFile(atPath: out) ? out : nil)
    }

    private static func findRegistryScript() -> String? {
        let path = NSHomeDirectory() +
            "/.appium/node_modules/appium-xcuitest-driver/node_modules/appium-ios-remotexpc/build/cli.js"
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    // MARK: - Errors
    enum HelperError: LocalizedError {
        case nodeNotFound, scriptNotFound, tunnelFailed(String), connectionFailed
        var errorDescription: String? {
            switch self {
            case .nodeNotFound: return "Node.js not found. Install: brew install node"
            case .scriptNotFound: return "Appium RemoteXPC script not found. Run: appium driver install xcuitest@12.5.0"
            case .tunnelFailed(let m): return "Tunnel setup failed: \(m)"
            case .connectionFailed: return "Could not connect to tunnel"
            }
        }
    }
}
