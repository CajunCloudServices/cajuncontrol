import Foundation

// Behavioral tests for WDA session-creation error handling (STEP 3):
//   1. An Appium error mentioning "not installed" / "bundle not found" must
//      throw WDAError.wdaNotInstalled and be surfaced WITHOUT retrying — the
//      fake Appium on :4723 must see exactly ONE POST /session.
//   2. A generic transient session failure must still retry (two POSTs) — we
//      only stop retrying for the deterministic install-missing case.
//   3. The isWDAInstallMissing predicate matches the right strings.
//
// Compiled together with the REAL Sources/Core/WDAController.swift +
// Sources/Core/CajunControlConfig.swift so this exercises production code,
// not a copy. The shell harness starts a fake Appium server on :4723 whose
// behavior is switched via the mode file.

let serverDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp"
let modeFile = "\(serverDir)/mode"
let countFile = "\(serverDir)/count"

var failures = 0
func expect(_ cond: Bool, _ label: String) {
    if cond { print("PASS: \(label)") }
    else { print("FAIL: \(label)"); failures += 1 }
}

// Warm up the config singleton (keychain lookup on first access) so the
// security call can't skew the timing assertions below.
_ = CajunControlConfig.shared

func setMode(_ mode: String) {
    try? mode.write(toFile: modeFile, atomically: true, encoding: .utf8)
}
func resetCount() {
    try? "0".write(toFile: countFile, atomically: true, encoding: .utf8)
}
func postCount() -> Int {
    Int((try? String(contentsOfFile: countFile, encoding: .utf8)) ?? "") ?? -1
}

// --- Predicate ---------------------------------------------------------------
expect(WDAController.isWDAInstallMissing("Failed to launch com.cajun.wdarunner.xctrunner: The application is not installed"),
       "isWDAInstallMissing matches 'not installed'")
expect(WDAController.isWDAInstallMissing("Failed to find bundle com.cajun.wdarunner.xctrunner: bundle not found"),
       "isWDAInstallMissing matches 'bundle not found'")
expect(!WDAController.isWDAInstallMissing("WebDriverAgentRunner is already running"),
       "isWDAInstallMissing ignores 'already running'")
expect(!WDAController.isWDAInstallMissing("Device TEST-UDID is not connected"),
       "isWDAInstallMissing ignores unrelated 'not connected'")

// --- Scenario 1: WDA not installed → wdaNotInstalled, NO retry -----------------
setMode("not_installed")
resetCount()
let start = Date()
do {
    let wda = WDAController(udid: "TEST-UDID", isSimulator: true)
    _ = try await wda.ensureSession()
    expect(false, "session creation with WDA not installed should throw")
} catch WDAError.wdaNotInstalled(_) {
    expect(true, "session creation throws WDAError.wdaNotInstalled")
} catch {
    expect(false, "session creation threw \(error) instead of wdaNotInstalled")
}
let elapsed = Date().timeIntervalSince(start)
expect(postCount() == 1, "WDA-not-installed failure is NOT retried (exactly 1 POST /session, saw \(postCount()))")
expect(elapsed < 3, "WDA-not-installed failure returns fast, no 5s retry sleep (\(String(format: "%.1f", elapsed))s)")

// --- Scenario 2: generic failure → retried once (2 POSTs) -----------------------
setMode("generic")
resetCount()
do {
    let wda = WDAController(udid: "TEST-UDID", isSimulator: true)
    _ = try await wda.ensureSession()
    expect(false, "session creation with generic failure should throw")
} catch WDAError.wdaNotInstalled(_) {
    expect(false, "generic failure must NOT be treated as wdaNotInstalled")
} catch {
    expect(true, "generic session failure still propagates")
}
expect(postCount() == 2, "generic failure is still retried (2 POSTs /session, saw \(postCount()))")

// --- Scenario 3: success → returns session id -----------------------------------
setMode("success")
resetCount()
do {
    let wda = WDAController(udid: "TEST-UDID", isSimulator: true)
    let sid = try await wda.ensureSession()
    expect(sid == "test-session-abc", "successful session creation returns the session id")
} catch {
    expect(false, "successful session creation threw: \(error)")
}
expect(postCount() == 1, "successful creation makes exactly 1 POST /session")

if failures > 0 { exit(1) }
