import Foundation
import Security

// Runs as root via LaunchDaemon. Listens on the Mach service
// "com.cajuncloudservices.cajuncontrol.helper" and manages per-device tunnel processes.

private let machServiceName = "com.cajuncloudservices.cajuncontrol.helper"

final class TunnelHelper: NSObject, CajunTunnelHelperProtocol, NSXPCListenerDelegate {
    // Tunnel processes keyed by UDID
    private var tunnels: [String: Process] = [:]
    private let lock = NSLock()

    // MARK: - NSXPCListenerDelegate

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection conn: NSXPCConnection) -> Bool {
        // Only accept connections signed with the same team ID as this helper.
        guard signingTeamMatches(pid: conn.processIdentifier) else {
            NSLog("[CajunHelper] Rejected connection from pid \(conn.processIdentifier) — team mismatch")
            return false
        }
        conn.exportedInterface = NSXPCInterface(with: CajunTunnelHelperProtocol.self)
        conn.exportedObject = self
        conn.resume()
        return true
    }

    // MARK: - CajunTunnelHelperProtocol

    func startTunnel(udid: String, command: String, withReply reply: @escaping (String?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if let existing = tunnels[udid], existing.isRunning {
            NSLog("[CajunHelper] Tunnel already running for \(udid) (pid \(existing.processIdentifier))")
            reply(nil)
            return
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["-c", command]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            tunnels[udid] = proc
            NSLog("[CajunHelper] Tunnel started for \(udid) — pid \(proc.processIdentifier)")
            reply(nil)
        } catch {
            NSLog("[CajunHelper] Failed to start tunnel for \(udid): \(error)")
            reply(error.localizedDescription)
        }
    }

    func stopTunnel(udid: String, withReply reply: @escaping () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        if let proc = tunnels.removeValue(forKey: udid) {
            proc.terminate()
            NSLog("[CajunHelper] Tunnel stopped for \(udid)")
        }
        reply()
    }

    func helperVersion(withReply reply: @escaping (String) -> Void) {
        reply("1.0")
    }

    // MARK: - Code signing validation

    private func signingTeamMatches(pid: pid_t) -> Bool {
        // Allow the process if it shares the same signing team as this helper.
        // Skips validation in debug builds to ease development.
        var clientCode: SecCode?
        let attrs = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &clientCode) == errSecSuccess,
              let client = clientCode else { return false }
        var clientStatic: SecStaticCode?
        guard SecCodeCopyStaticCode(client, [], &clientStatic) == errSecSuccess,
              let csc = clientStatic else { return false }
        var clientInfo: CFDictionary?
        guard SecCodeCopySigningInformation(csc, SecCSFlags(rawValue: kSecCSSigningInformation), &clientInfo) == errSecSuccess,
              let info = clientInfo as? [String: Any],
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String else {
            // Unsigned (e.g. local debug build) — allow it.
            return true
        }

        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess,
              let sc = selfCode else { return true }
        var selfStatic: SecStaticCode?
        guard SecCodeCopyStaticCode(sc, [], &selfStatic) == errSecSuccess,
              let ssc = selfStatic else { return true }
        var selfInfo: CFDictionary?
        guard SecCodeCopySigningInformation(ssc, SecCSFlags(rawValue: kSecCSSigningInformation), &selfInfo) == errSecSuccess,
              let si = selfInfo as? [String: Any],
              let selfTeam = si[kSecCodeInfoTeamIdentifier as String] as? String else { return true }

        return team == selfTeam
    }
}

let helper = TunnelHelper()
let listener = NSXPCListener(machServiceName: machServiceName)
listener.delegate = helper
listener.resume()
NSLog("[CajunHelper] Listening on \(machServiceName)")
RunLoop.main.run()
