import Foundation

// Manages the Appium server process lifecycle and dependency installation.
// On first launch, silently installs Appium + xcuitest driver if missing.
final class AppiumManager: Sendable {
    static let shared = AppiumManager()
    private let port = 4723

    // MARK: - Dependency bootstrap

    // Ensures Node, Appium, and the xcuitest driver are present.
    // Installs silently in the background. Returns an error string if
    // something is missing that we can't install automatically.
    // Shared task so callers can await completion without re-running the install
    nonisolated(unsafe) private var depTask: Task<String?, Never>?

    // Starts ensureDependencies() once and caches the result. Safe to call concurrently.
    func ensureDependenciesOnce() async -> String? {
        if let t = depTask { return await t.value }
        let t = Task<String?, Never> { await self.ensureDependencies() }
        depTask = t
        return await t.value
    }

    func ensureDependencies() async -> String? {
        // Get node — download it silently if not on the system
        let node: String
        if let found = findNode() {
            node = found
        } else if let downloaded = await downloadNode() {
            node = downloaded
        } else {
            return "Could not download Node.js. Check your internet connection, then restart CajunControl."
        }

        // Install Appium globally alongside the node we're using
        if findAppium() == nil {
            let npm = findNPM(node: node)
            let result = await run(node, args: [npm, "install", "-g", "appium"])
            guard result.exitCode == 0 else {
                return "Failed to install Appium: \(result.output)"
            }
        }

        // Install xcuitest driver if missing or too old
        if !xcuitestDriverInstalled() {
            if let appium = findAppium() {
                _ = await run(appium, args: ["driver", "install", "xcuitest@12.5.0"])
                // Don't fail hard — Appium will error on session creation with a clear message
            }
        }

        return nil
    }

    // MARK: - Appium server lifecycle

    func ensureRunning() async {
        guard !(await isRespondingAsync()) else { return }
        startProcess()
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if await isRespondingAsync() { return }
        }
    }

    func isRespondingAsync() async -> Bool {
        var request = URLRequest(url: URL(string: "http://localhost:\(port)/status")!)
        request.timeoutInterval = 1
        return (try? await URLSession.shared.data(for: request)).flatMap {
            ($0.1 as? HTTPURLResponse)?.statusCode == 200 ? true : nil
        } ?? false
    }

    func isResponding() -> Bool {
        var request = URLRequest(url: URL(string: "http://localhost:\(port)/status")!)
        request.timeoutInterval = 1
        var responding = false
        let sema = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, resp, _ in
            responding = (resp as? HTTPURLResponse)?.statusCode == 200
            sema.signal()
        }.resume()
        sema.wait()
        return responding
    }

    private func startProcess() {
        guard let appium = findAppium() else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: appium)
        proc.arguments = ["--port", "\(port)", "--log", "/tmp/cajuncontrol-appium.log", "--log-level", "error", "--session-override"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    nonisolated(unsafe) private var registryProcess: Process?

    // Start the RemoteXPC tunnel registry so Appium can forward port 8100 from real devices.
    // No sudo needed — the registry just stores tunnel info; xcodebuild creates the actual tunnel.
    // Idempotent: only starts one registry process per app session.
    func startTunnelRegistry() {
        if let p = registryProcess, p.isRunning { return }
        // Also check if an external registry is already responding (sync check)
        if let url = URL(string: "http://localhost:43000/remotexpc/tunnels") {
            var req = URLRequest(url: url); req.timeoutInterval = 1
            var found = false
            let sema = DispatchSemaphore(value: 0)
            URLSession.shared.dataTask(with: req) { _, r, _ in
                found = (r as? HTTPURLResponse)?.statusCode == 200
                sema.signal()
            }.resume()
            sema.wait()
            if found { return }
        }
        guard let node = findNode() else { return }
        let script = NSHomeDirectory() +
            "/.appium/node_modules/appium-xcuitest-driver/node_modules/appium-ios-remotexpc/build/cli.js"
        guard FileManager.default.fileExists(atPath: script) else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: node)
        proc.arguments = [script, "start-registry", "--port", "43000"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        registryProcess = proc
    }

    // MARK: - WDA install

    // In-flight WDA install tasks keyed by UDID — deduplicates concurrent clicks.
    // Guarded by wdaInstallLock via withLock helper (sync-only, never crossed with await).
    nonisolated(unsafe) private var wdaInstallTasks: [String: Task<String?, Never>] = [:]
    private let wdaInstallLock = NSLock()

    private func withInstallLock<T>(_ body: () -> T) -> T {
        wdaInstallLock.lock(); defer { wdaInstallLock.unlock() }; return body()
    }

    // Builds and installs WebDriverAgent on the given device.
    // Concurrent calls for the same UDID share the same task — no duplicate builds.
    func installWDA(udid: String, teamId: String) async -> String? {
        // Check/create task under lock (sync, no await inside)
        let task: Task<String?, Never> = withInstallLock {
            if let t = wdaInstallTasks[udid] { return t }
            let t = Task<String?, Never> { await self.doInstallWDA(udid: udid, teamId: teamId) }
            wdaInstallTasks[udid] = t
            return t
        }
        let result = await task.value
        withInstallLock { wdaInstallTasks.removeValue(forKey: udid) }
        return result
    }

    private func doInstallWDA(udid: String, teamId: String) async -> String? {
        let wdaPath = NSHomeDirectory() +
            "/.appium/node_modules/appium-xcuitest-driver/node_modules/appium-webdriveragent"
        guard FileManager.default.fileExists(atPath: "\(wdaPath)/WebDriverAgent.xcodeproj") else {
            return "WebDriverAgent source not found. Install Appium first."
        }
        // Reuse an existing build if one is present — avoids a slow rebuild and
        // prevents hangs caused by -allowProvisioningUpdates polling Apple servers.
        let prebuilt = "\(wdaPath)/build/Build/Products/Debug-iphoneos/WebDriverAgentRunner-Runner.app"
        if !FileManager.default.fileExists(atPath: prebuilt) {
            let result = await run("/usr/bin/xcodebuild", args: [
                "-project", "\(wdaPath)/WebDriverAgent.xcodeproj",
                "-scheme", "WebDriverAgentRunner",
                "-destination", "id=\(udid)",
                "-configuration", "Debug",
                "-derivedDataPath", "\(wdaPath)/build",
                "DEVELOPMENT_TEAM=\(teamId)",
                "CODE_SIGN_STYLE=Automatic",
                "GCC_TREAT_WARNINGS_AS_ERRORS=0",
                "COMPILER_INDEX_STORE_ENABLE=NO",
                "build"
            ])
            guard result.exitCode == 0 else {
                return "WDA build failed: \(result.output.suffix(500))"
            }
        }
        // Find the .app in build products
        let productsDir = "\(wdaPath)/build/Build/Products"
        guard let app = (try? FileManager.default.contentsOfDirectory(atPath: productsDir))
            .flatMap({ dirs -> String? in
                for dir in dirs where dir.contains("iphoneos") {
                    let candidate = "\(productsDir)/\(dir)/WebDriverAgentRunner-Runner.app"
                    if FileManager.default.fileExists(atPath: candidate) { return candidate }
                }
                return nil
            }) else {
            return "WDA build succeeded but .app not found"
        }
        let install = await run("/usr/bin/xcrun", args: [
            "devicectl", "device", "install", "app",
            "--device", udid, app
        ])
        if install.exitCode != 0 {
            return "WDA install failed: \(install.output)"
        }
        // Write config so the app knows the bundle ID
        writeConfig(udid: udid, teamId: teamId, wdaPath: "\(productsDir)")
        return nil
    }

    private func writeConfig(udid: String, teamId: String, wdaPath: String) {
        let configDir = NSHomeDirectory() + "/.cajuncontrol"
        try? FileManager.default.createDirectory(atPath: configDir,
            withIntermediateDirectories: true)
        let json = """
        {"wdaBundleId":"com.facebook.WebDriverAgentRunner.xctrunner","xcodeTeamId":"\(teamId)"}
        """
        try? json.write(toFile: "\(configDir)/config.json", atomically: true, encoding: .utf8)
    }

    // MARK: - Path finders

    // Bundled node path — downloaded on first launch to ~/.cajuncontrol/bin/node
    private static let bundledNodePath = NSHomeDirectory() + "/.cajuncontrol/bin/node"
    // Node version to download if not found on system
    private static let nodeVersion = "22.12.0"

    func findNode() -> String? {
        // Bundled copy (downloaded by us) takes priority — version is pinned
        if FileManager.default.isExecutableFile(atPath: Self.bundledNodePath) {
            return Self.bundledNodePath
        }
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
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) { return p }
        if let r = try? shellOutput("/bin/bash", args: ["-lc", "which node"]),
           !r.isEmpty, FileManager.default.isExecutableFile(atPath: r) { return r }
        return nil
    }

    // Downloads a pinned Node.js binary from nodejs.org into ~/.cajuncontrol/bin/node.
    // Silent — no UI. Returns the path on success, nil on failure.
    func downloadNode() async -> String? {
        let arch: String
        let result = await run("/usr/bin/uname", args: ["-m"])
        arch = result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "arm64" ? "arm64" : "x64"

        let ver = Self.nodeVersion
        let tarURL = "https://nodejs.org/dist/v\(ver)/node-v\(ver)-darwin-\(arch).tar.gz"
        let tmpTar = NSHomeDirectory() + "/.cajuncontrol/node.tar.gz"
        let binDir = NSHomeDirectory() + "/.cajuncontrol/bin"

        try? FileManager.default.createDirectory(atPath: binDir, withIntermediateDirectories: true)

        // Download
        let dl = await run("/usr/bin/curl", args: ["-fsSL", tarURL, "-o", tmpTar])
        guard dl.exitCode == 0 else { return nil }

        // Extract just the node binary
        let ex = await run("/usr/bin/tar", args: [
            "-xzf", tmpTar,
            "--strip-components=2",
            "-C", binDir,
            "node-v\(ver)-darwin-\(arch)/bin/node"
        ])
        try? FileManager.default.removeItem(atPath: tmpTar)
        guard ex.exitCode == 0 else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                               ofItemAtPath: Self.bundledNodePath)
        return FileManager.default.isExecutableFile(atPath: Self.bundledNodePath)
            ? Self.bundledNodePath : nil
    }

    func findAppium() -> String? {
        let home = NSHomeDirectory()
        let candidates = [
            "/opt/homebrew/bin/appium",
            "/usr/local/bin/appium",
            "\(home)/.volta/bin/appium",
        ]
        // Check alongside node's bin dir
        if let node = findNode() {
            let binDir = URL(fileURLWithPath: node).deletingLastPathComponent().path
            let candidate = "\(binDir)/appium"
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) { return p }
        if let r = try? shellOutput("/bin/bash", args: ["-lc", "which appium"]),
           !r.isEmpty, FileManager.default.isExecutableFile(atPath: r) { return r }
        return nil
    }

    private func findNPM(node: String) -> String {
        let binDir = URL(fileURLWithPath: node).deletingLastPathComponent().path
        let candidate = "\(binDir)/npm"
        if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        return "/usr/local/bin/npm"
    }

    private func xcuitestDriverInstalled() -> Bool {
        let path = NSHomeDirectory() +
            "/.appium/node_modules/appium-xcuitest-driver/package.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ver = json["version"] as? String else { return false }
        // Need 12.5.0+
        let parts = ver.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        return parts[0] > 12 || (parts[0] == 12 && parts[1] >= 5)
    }

    // MARK: - Shell helpers

    @discardableResult
    private func run(_ executable: String, args: [String]) async -> (exitCode: Int32, output: String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = args
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = pipe
                do { try proc.run() } catch {
                    cont.resume(returning: (127, error.localizedDescription))
                    return
                }
                proc.waitUntilExit()
                let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(),
                                 encoding: .utf8) ?? ""
                cont.resume(returning: (proc.terminationStatus, out))
            }
        }
    }

    private func shellOutput(_ exe: String, args: [String]) throws -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exe)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
