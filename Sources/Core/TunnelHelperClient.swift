import Foundation
import ServiceManagement

// Main app side: registers the privileged helper via SMAppService and calls it via XPC.
// The helper runs as root and manages RemoteXPC tunnel processes per device.
enum TunnelHelperClient {
    private static let helperLabel = "com.cajuncloudservices.cajuncontrolhelper"
    private static let plistName   = "com.cajuncloudservices.cajuncontrolhelper.plist"

    // MARK: - Registration

    // Register the LaunchDaemon helper. Call once at app startup.
    // First run: macOS shows a one-time System Settings → Login Items prompt.
    // Subsequent runs: no-op if already registered.
    static func register() {
        let svc = SMAppService.daemon(plistName: plistName)
        switch svc.status {
        case .enabled:
            return  // already good
        case .requiresApproval:
            SMAppService.openSystemSettingsLoginItems()
        default:
            do {
                try svc.register()
                if svc.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } catch {
                NSLog("[TunnelHelperClient] register failed: \(error)")
            }
        }
    }

    static var isInstalled: Bool {
        SMAppService.daemon(plistName: plistName).status == .enabled
    }

    // MARK: - Tunnel management

    // Start the RemoteXPC tunnel for a device. Builds the shell command from the
    // user's node + Appium paths and hands it to the root helper to execute.
    static func startTunnel(udid: String) async throws {
        let node   = try findNode()
        let script = try findRegistryScript()
        // Start registry (idempotent — node detects it's already up) then create tunnel.
        let cmd = "\(node) \(script) start-registry --port 43000 & sleep 1 && \(node) \(script) create-tunnel --udid \(udid) --registryPort 43000"
        return try await withCheckedThrowingContinuation { cont in
            guard let proxy = makeProxy() else {
                cont.resume(throwing: HelperError.connectionFailed)
                return
            }
            proxy.startTunnel(udid: udid, command: cmd) { errMsg in
                if let msg = errMsg {
                    cont.resume(throwing: HelperError.tunnelFailed(msg))
                } else {
                    cont.resume()
                }
            }
        }
    }

    static func stopTunnel(udid: String) async {
        guard let proxy = makeProxy() else { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            proxy.stopTunnel(udid: udid) { cont.resume() }
        }
    }

    // MARK: - XPC connection

    private static func makeProxy() -> CajunTunnelHelperProtocol? {
        let conn = NSXPCConnection(machServiceName: helperLabel, options: .privileged)
        conn.remoteObjectInterface = NSXPCInterface(with: CajunTunnelHelperProtocol.self)
        conn.invalidationHandler = { NSLog("[TunnelHelperClient] connection invalidated") }
        conn.resume()
        return conn.remoteObjectProxyWithErrorHandler { err in
            NSLog("[TunnelHelperClient] XPC error: \(err)")
        } as? CajunTunnelHelperProtocol
    }

    // MARK: - Path resolution

    private static func findNode() throws -> String {
        // Prefer the bundled copy downloaded by AppiumManager (version-pinned)
        let bundled = NSHomeDirectory() + "/.cajuncontrol/bin/node"
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }

        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "\(home)/.volta/bin/node",
        ]
        if let ver = try? String(contentsOfFile: "\(home)/.nvm/alias/default", encoding: .utf8)
                                .trimmingCharacters(in: .whitespacesAndNewlines) {
            let nvmNode = "\(home)/.nvm/versions/node/\(ver)/bin/node"
            if FileManager.default.isExecutableFile(atPath: nvmNode) { return nvmNode }
        }
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-lc", "which node"]
        let pipe = Pipe()
        proc.standardOutput = pipe; proc.standardError = Pipe()
        try? proc.run(); proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !out.isEmpty && FileManager.default.isExecutableFile(atPath: out) { return out }
        throw HelperError.nodeNotFound
    }

    private static func findRegistryScript() throws -> String {
        let home = NSHomeDirectory()
        let path = "\(home)/.appium/node_modules/appium-xcuitest-driver/node_modules/appium-ios-remotexpc/build/cli.js"
        guard FileManager.default.fileExists(atPath: path) else {
            throw HelperError.scriptNotFound(path)
        }
        return path
    }

    // MARK: - Errors

    enum HelperError: LocalizedError {
        case connectionFailed
        case tunnelFailed(String)
        case nodeNotFound
        case scriptNotFound(String)

        var errorDescription: String? {
            switch self {
            case .connectionFailed:
                return "CajunControl helper is not running. Open System Settings → General → Login Items and enable it."
            case .tunnelFailed(let m):
                return "Tunnel failed: \(m)"
            case .nodeNotFound:
                return "Node.js not found. Install it via Homebrew: brew install node"
            case .scriptNotFound(let p):
                return "Appium RemoteXPC script not found at \(p). Run: appium driver install xcuitest@12.5.0"
            }
        }
    }
}
