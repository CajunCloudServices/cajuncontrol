import Foundation

// Live progress steps for the in-app WDA install. The installer classifies
// xcodebuild's streaming output into coarse user-facing states so the UI can
// show "Compiling… / Signing… / Installing…" in real time instead of raw build
// noise or a bare spinner.
enum WDAInstallPhase: Sendable, Equatable {
    case preparing
    case cloning
    case compiling
    case signing
    case installing
    case done
    case failed(String)

    var displayText: String {
        switch self {
        case .preparing:  return "Preparing…"
        case .cloning:    return "Cloning WebDriverAgent…"
        case .compiling:  return "Compiling…"
        case .signing:    return "Signing…"
        case .installing: return "Installing…"
        case .done:       return "Done"
        case .failed(let m): return m
        }
    }
}

struct WDAInstallError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// Runs the one-time WebDriverAgent provisioning flow — the same steps as
// `cajunctl install-wda` — but with xcodebuild/git/devicectl/simctl run as
// Process objects whose stdout+stderr are drained live and classified into
// progress steps. Lets the app show "Compiling… → Signing… → Installing…" as
// the build actually progresses, instead of freezing until the process exits.
// `onStep` is invoked on the main actor with the latest human-readable step.
final class WDAInstaller {
    static let shared = WDAInstaller()
    private init() {}

    func install(udid: String,
                 isSimulator: Bool,
                 deviceName: String,
                 onStep: @escaping @MainActor (String) -> Void) async throws -> String {
        let tracker = PhaseTracker { phase in
            Task { @MainActor in onStep(phase.displayText) }
        }
        tracker.update(.preparing)

        // 1. Locate the WDA source: prefer Appium's bundled copy (already on
        //    disk, no clone needed), else CAJUN_WDA_PATH / ~/WebDriverAgent,
        //    cloning it if missing — mirrors `cajunctl install-wda`.
        let wdaPath = try await Self.locateWDASource(tracker: tracker)

        // 2. Build WebDriverAgentRunner for the target device. Real devices need
        //    a Development team for code signing.
        var buildArgs = [
            "xcodebuild",
            "-project", "\(wdaPath)/WebDriverAgent.xcodeproj",
            "-scheme", "WebDriverAgentRunner",
            "-destination", "id=\(udid)",
            "-configuration", "Debug",
            "-derivedDataPath", "\(wdaPath)/build",
            "build"
        ]
        if !isSimulator {
            guard let teamId = CajunControlConfig.resolveTeamId() else {
                throw WDAInstallError("No Apple Development team ID found for \(deviceName). Add a Development certificate in Xcode → Settings → Accounts, then try again.")
            }
            buildArgs += ["DEVELOPMENT_TEAM=\(teamId)", "CODE_SIGN_STYLE=Automatic"]
        }

        tracker.update(.compiling)
        let buildExit = await Self.runProcess(executable: "/usr/bin/xcodebuild",
                                              arguments: buildArgs,
                                              tracker: tracker)
        guard buildExit == 0 else {
            throw WDAInstallError("xcodebuild failed for \(deviceName) (exit \(buildExit))")
        }

        // 3. Locate the freshly built *-Runner.app (iphoneos or iphonesimulator).
        let appPath = try Self.findRunnerApp(wdaPath: wdaPath, isSimulator: isSimulator)

        // 4. Install onto the device.
        tracker.update(.installing)
        let installExit: Int32
        if isSimulator {
            installExit = await Self.runProcess(executable: "/usr/bin/xcrun",
                                                arguments: ["simctl", "install", udid, appPath],
                                                tracker: tracker)
        } else {
            installExit = await Self.runProcess(executable: "/usr/bin/xcrun",
                                                arguments: ["devicectl", "device", "install", "app",
                                                            "--device", udid, appPath],
                                                tracker: tracker)
        }
        guard installExit == 0 else {
            throw WDAInstallError("WDA install failed on \(deviceName) (exit \(installExit))")
        }

        // 5. Persist the installed bundle ID so the app targets the right WDA,
        //    preserving any existing config (e.g. xcodeTeamId).
        let bundleId = Self.readBundleID(fromApp: appPath) ?? ""
        try Self.persistWdaBundleId(bundleId)

        tracker.update(.done)
        return bundleId
    }

    // Classifies one line of build/install output into a progress step. Pure
    // and deterministic so it can be unit-tested. Returns nil for noise.
    static func classify(_ line: String) -> WDAInstallPhase? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.contains("error:") || lower.contains("** build failed **") {
            return .failed(trimmed)
        }
        if lower.contains("signing identity") || lower.contains("codesign") {
            return .signing
        }
        if lower.contains("swiftcompile") || lower.contains("compileswift") ||
           lower.contains("compilec") || lower.contains("compilexib") ||
           lower.contains("swiftdriver") || lower.contains("swiftemitmodule") ||
           lower.contains("preprocess") || lower.contains("phasescriptexecution") ||
           lower.contains("processinfoplistfile") || lower.contains("copyswiftlibs") ||
           lower.hasPrefix("ld ") || lower.contains(" ld ") {
            return .compiling
        }
        return nil
    }

    // Resolves where the WebDriverAgent source lives, cloning it if needed.
    private static func locateWDASource(tracker: PhaseTracker) async throws -> String {
        let appiumWDA = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".appium/node_modules/appium-xcuitest-driver/node_modules/appium-webdriveragent")
            .path
        if FileManager.default.fileExists(atPath: "\(appiumWDA)/WebDriverAgent.xcodeproj") {
            return appiumWDA
        }
        var wdaPath = ProcessInfo.processInfo.environment["CAJUN_WDA_PATH"] ?? ""
        if wdaPath.isEmpty {
            wdaPath = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("WebDriverAgent").path
        }
        if !FileManager.default.fileExists(atPath: "\(wdaPath)/WebDriverAgent.xcodeproj") {
            tracker.update(.cloning)
            let parent = (wdaPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: parent,
                                                     withIntermediateDirectories: true)
            let exit = await Self.runProcess(executable: "/usr/bin/git",
                                             arguments: ["clone", "--depth", "1",
                                                         "https://github.com/appium/WebDriverAgent.git",
                                                         wdaPath],
                                             tracker: tracker)
            guard exit == 0 else {
                throw WDAInstallError("Failed to clone WebDriverAgent (exit \(exit))")
            }
        }
        return wdaPath
    }

    // Finds the built *-Runner.app for the target SDK inside the WDA build dir.
    private static func findRunnerApp(wdaPath: String, isSimulator: Bool) throws -> String {
        let sdk = isSimulator ? "iphonesimulator" : "iphoneos"
        let productsURL = URL(fileURLWithPath: wdaPath).appendingPathComponent("build/Build/Products")
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: productsURL,
                                             includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles]) else {
            throw WDAInstallError("Build succeeded but no products directory at \(productsURL.path)")
        }
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasSuffix("-Runner.app") else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue,
                  url.path.contains("/\(sdk)/") else { continue }
            return url.path
        }
        throw WDAInstallError("Build succeeded but no \(sdk) *-Runner.app found under \(productsURL.path)")
    }

    private static func readBundleID(fromApp appPath: String) -> String? {
        guard let plist = NSDictionary(contentsOfFile: "\(appPath)/Info.plist") else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }

    // Merges the installed bundle ID into ~/.cajuncontrol/config.json without
    // clobbering other keys (e.g. xcodeTeamId).
    private static func persistWdaBundleId(_ bundleId: String) throws {
        let configURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cajuncontrol/config.json")
        try? FileManager.default.createDirectory(at: configURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        var dict: [String: String] = [:]
        if let data = try? Data(contentsOf: configURL),
           let existing = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            dict = existing
        }
        dict["wdaBundleId"] = bundleId
        let data = try JSONSerialization.data(withJSONObject: dict)
        try data.write(to: configURL, options: .atomic)
    }

    // Runs a subprocess with stdout+stderr drained live. Each line is classified
    // into a progress step; both pipes are read concurrently so a chatty stderr
    // can never deadlock a build. Returns the process exit code.
    private static func runProcess(executable: String,
                                   arguments: [String],
                                   tracker: PhaseTracker) async -> Int32 {
        await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
            DispatchQueue.global().async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executable)
                proc.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe
                do {
                    try proc.run()
                } catch {
                    cont.resume(returning: 127)
                    return
                }
                let group = DispatchGroup()
                spawnDrain(outPipe.fileHandleForReading, tracker: tracker, group: group)
                spawnDrain(errPipe.fileHandleForReading, tracker: tracker, group: group)
                proc.waitUntilExit()
                group.wait()
                cont.resume(returning: proc.terminationStatus)
            }
        }
    }

    // Reads a pipe to EOF on a background queue, emitting phase changes as lines
    // arrive. Only Sendable state (the tracker) crosses thread boundaries.
    private static func spawnDrain(_ fh: FileHandle, tracker: PhaseTracker, group: DispatchGroup) {
        let box = FileHandleBox(fh)
        group.enter()
        DispatchQueue.global().async {
            var buffer = ""
            while true {
                let data = box.fh.availableData
                if data.isEmpty { break }
                buffer += String(data: data, encoding: .utf8) ?? ""
                let parts = buffer.split(separator: "\n", omittingEmptySubsequences: false)
                guard parts.count > 1 else { continue }
                buffer = String(parts.last!)
                for part in parts.dropLast() {
                    if let phase = classify(String(part)) {
                        tracker.update(phase)
                    }
                }
            }
            if !buffer.isEmpty, let phase = classify(buffer) {
                tracker.update(phase)
            }
            group.leave()
        }
    }
}

// Dedupes phase emissions so the UI only reacts to actual state changes, not to
// every matching build line. Thread-safe: called from the pipe-drain queues.
final class PhaseTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var last: WDAInstallPhase?
    private let onPhase: @Sendable (WDAInstallPhase) -> Void

    init(onPhase: @escaping @Sendable (WDAInstallPhase) -> Void) {
        self.onPhase = onPhase
    }

    func update(_ phase: WDAInstallPhase) {
        lock.lock()
        let changed = phase != last
        if changed { last = phase }
        lock.unlock()
        if changed { onPhase(phase) }
    }
}

// Process/FileHandle are not Sendable; this lets the drain queues carry the
// handle without tripping Swift 6 strict-concurrency checking.
private final class FileHandleBox: @unchecked Sendable {
    let fh: FileHandle
    init(_ fh: FileHandle) { self.fh = fh }
}
