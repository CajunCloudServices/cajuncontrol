import Foundation

// Shared XPC protocol between CajunControl and CajunControlHelper.
// Duplicated in each target — no shared framework needed.
// The @objc name must match exactly on both sides.
@objc(CajunTunnelHelperProtocol)
protocol CajunTunnelHelperProtocol {
    // Run command as root to start the RemoteXPC tunnel for a device.
    // command is the full shell command string. reply(nil) = success, reply("err") = failure.
    func startTunnel(udid: String, command: String, withReply reply: @escaping (String?) -> Void)
    // Kill the tunnel process for this UDID.
    func stopTunnel(udid: String, withReply reply: @escaping () -> Void)
    // Liveness check — returns version string.
    func helperVersion(withReply reply: @escaping (String) -> Void)
}
