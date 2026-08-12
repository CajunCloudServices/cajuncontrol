import Foundation

@MainActor
final class SimulatorController: ObservableObject {
    @Published var devices: [SimDevice] = []
    @Published var selectedDeviceId: String?
    @Published var isRefreshing = false
    
    nonisolated func runSimctl(_ args: [String]) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl"] + args
            let pipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = errPipe
            // Drain stderr asynchronously to prevent pipe deadlock on large output
            errPipe.fileHandleForReading.readabilityHandler = { _ in }
            proc.terminationHandler = { p in
                errPipe.fileHandleForReading.readabilityHandler = nil
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: data, encoding: .utf8) ?? ""
                cont.resume(returning: out)
            }
            do {
                try proc.run()
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
    
    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let json = try await runSimctl(["list", "devices", "--json"])
            guard let data = json.data(using: .utf8),
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let devicesMap = obj["devices"] as? [String: [[String: Any]]] else { return }
            
            var result: [SimDevice] = []
            for (runtime, devArr) in devicesMap {
                for d in devArr {
                    guard let udid = d["udid"] as? String,
                          let name = d["name"] as? String,
                          let state = d["state"] as? String,
                          let available = d["isAvailable"] as? Bool,
                          available else { continue }
                    result.append(SimDevice(udid: udid, name: name, state: state, runtime: runtime))
                }
            }
            devices = result.sorted { $0.name < $1.name }
        } catch {}
    }
    
    nonisolated func boot(_ udid: String) async throws {
        _ = try await runSimctl(["boot", udid])
    }
    
    nonisolated func shutdown(_ udid: String) async throws {
        _ = try await runSimctl(["shutdown", udid])
    }
    
    nonisolated func screenshot(_ udid: String) async throws -> Data {
        // simctl io does not support stdout; write to temp file
        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".png")
        return try await withCheckedThrowingContinuation { cont in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl", "io", udid, "screenshot", tmpURL.path]
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            proc.terminationHandler = { _ in
                do {
                    let data = try Data(contentsOf: tmpURL)
                    try? FileManager.default.removeItem(at: tmpURL)
                    cont.resume(returning: data)
                } catch {
                    cont.resume(throwing: CajunError.screenshotFailed)
                }
            }
            do { try proc.run() } catch { cont.resume(throwing: error) }
        }
    }
    
    nonisolated func launchApp(_ udid: String, bundleId: String) async throws {
        _ = try await runSimctl(["launch", udid, bundleId])
    }
    
    nonisolated func terminateApp(_ udid: String, bundleId: String) async throws {
        _ = try await runSimctl(["terminate", udid, bundleId])
    }
    
    nonisolated func listApps(_ udid: String) async throws -> [InstalledApp] {
        let json = try await runSimctl(["listapps", udid])
        guard let data = json.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
            return []
        }
        return obj.compactMap { (bundleId, info) -> InstalledApp? in
            let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? bundleId
            return InstalledApp(bundleId: bundleId, name: name)
        }.sorted { $0.name < $1.name }
    }
    
    nonisolated func typeText(_ text: String, inDevice udid: String) async throws {
        // Strategy: write text to simulator pasteboard, then inject Cmd+V
        // Step 1: set the simulator's pasteboard content
        _ = try await runSimctl(["pbpaste", udid, "set", text])  
        // Step 2: inject Cmd+V via CGEvent (done by TouchInjector)
    }
}

enum CajunError: Error, Sendable {
    case screenshotFailed
    case deviceNotFound
    case noSimulatorWindow
}
