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
    
    nonisolated func openURL(_ url: String, udid: String) async throws {
        _ = try await runSimctl(["openurl", udid, url])
    }
    
    nonisolated func setLocation(lat: Double, lon: Double, udid: String) async throws {
        _ = try await runSimctl(["location", udid, "set", "\(lat),\(lon)"])
    }
    
    nonisolated func clearLocation(udid: String) async throws {
        _ = try await runSimctl(["location", udid, "clear"])
    }
    
    nonisolated func pasteboardSet(_ text: String, udid: String) async throws {
        // Use pbcopy subcommand — pipe text via stdin
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            proc.arguments = ["simctl", "pbcopy", udid]
            let pipe = Pipe()
            proc.standardInput = pipe
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            // Use nonisolated(unsafe) to allow mutation across concurrent contexts safely here:
            // terminationHandler fires after proc.run() succeeds, so catch and handler are mutually exclusive.
            nonisolated(unsafe) var resumed = false
            proc.terminationHandler = { _ in
                if !resumed { resumed = true; cont.resume() }
            }
            do {
                try proc.run()
                // Write asynchronously to avoid blocking on large text
                DispatchQueue.global().async {
                    if let data = text.data(using: .utf8) {
                        pipe.fileHandleForWriting.write(data)
                    }
                    pipe.fileHandleForWriting.closeFile()
                }
            } catch {
                if !resumed { resumed = true; cont.resume(throwing: error) }
            }
        }
    }
    
    nonisolated func pasteboardGet(udid: String) async throws -> String {
        return try await runSimctl(["pbpaste", udid])
    }
    
    nonisolated func pushNotification(udid: String, bundleId: String, payload: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: payload, options: .prettyPrinted)
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try data.write(to: tmpURL)
        defer { try? FileManager.default.removeItem(at: tmpURL) }
        _ = try await runSimctl(["push", udid, bundleId, tmpURL.path])
    }
    
    nonisolated func privacy(action: String, service: String, bundleId: String, udid: String) async throws {
        // action: grant | revoke | reset
        // service: camera, microphone, photos, location, contacts, calendar, reminders, bluetooth, network, speech, notifications
        _ = try await runSimctl(["privacy", udid, action, service, bundleId])
    }
    
    nonisolated func setStatusBar(udid: String, time: String? = "9:41", batteryState: String? = "charged", batteryLevel: Int? = 100, wifiBars: Int? = 3) async throws {
        var args = ["status_bar", udid, "override"]
        if let t = time         { args += ["--time", t] }
        if let s = batteryState { args += ["--batteryState", s] }
        if let l = batteryLevel { args += ["--batteryLevel", "\(l)"] }
        if let w = wifiBars     { args += ["--wifiBars", "\(w)"] }
        _ = try await runSimctl(args)
    }
    
    nonisolated func clearStatusBar(udid: String) async throws {
        _ = try await runSimctl(["status_bar", udid, "clear"])
    }
    
    func deviceInfo(udid: String) -> [String: String]? {
        return devices.first(where: { $0.udid == udid }).map { device in
            [
                "name": device.name,
                "udid": device.udid,
                "state": device.state,
                "os_version": device.osVersion,
                "runtime": device.runtime
            ]
        }
    }
    
    nonisolated func eraseDevice(udid: String) async throws {
        _ = try await runSimctl(["erase", udid])
    }
    
    nonisolated func startVideoRecording(udid: String, outputPath: String) throws -> Process {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        proc.arguments = ["simctl", "io", udid, "recordVideo", "--force", outputPath]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        return proc
    }
}

enum CajunError: Error, Sendable {
    case screenshotFailed
    case deviceNotFound
    case noSimulatorWindow
}
