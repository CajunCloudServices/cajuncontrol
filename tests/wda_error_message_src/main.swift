// Behavioral tests for the WDAErrorMessage formatter — validates that real
// failure messages (WDAError descriptions, devicectl stderr, Appium errors)
// map to clear, self-contained in-app messages with a reason and a next step,
// and that NO output mentions a terminal command ("cajunctl", "Terminal",
// "appium --port", "xcode-select").
//
// Compiled + run by tests/wda_error_message_test.sh (requires macOS swiftc).
import Foundation

var passed = 0
var failed = 0

func expect(_ output: String, contains needle: String, _ label: String) {
    if output.localizedCaseInsensitiveContains(needle) {
        passed += 1
        print("PASS: \(label)")
    } else {
        failed += 1
        print("FAIL: \(label)\n  expected to contain: \(needle)\n  got:                \(output)")
    }
}

func expectNo(_ output: String, contains needle: String, _ label: String) {
    if output.localizedCaseInsensitiveContains(needle) {
        failed += 1
        print("FAIL: \(label)\n  should NOT contain: \(needle)\n  got:                \(output)")
    } else {
        passed += 1
        print("PASS: \(label)")
    }
}

func expectPrefix(_ output: String, _ prefix: String, _ label: String) {
    if output.hasPrefix(prefix) {
        passed += 1
        print("PASS: \(label)")
    } else {
        failed += 1
        print("FAIL: \(label)\n  expected prefix: \(prefix)\n  got:             \(output)")
    }
}

let forbidden = ["cajunctl", "terminal", "appium --port", "xcode-select", "install-wda"]

// --- Device not connected / trusted ------------------------------------------
let notConnected = WDAErrorMessage.format("Real device ABC is not connected. Plug it in, unlock it, and tap \"Trust\"...")
expectPrefix(notConnected, "Could not connect:", "not-connected starts with 'Could not connect:'")
expect(notConnected, contains: "isn't connected", "not-connected explains the reason")
expect(notConnected, contains: "unlocked and trusted", "not-connected gives a next step")
for f in forbidden { expectNo(notConnected, contains: f, "not-connected has no '\(f)'") }

// --- Team ID / signing --------------------------------------------------------
let teamId = WDAErrorMessage.format("No Apple Development team ID found. Add a Development certificate in Xcode → Settings → Accounts, then try again.")
expectPrefix(teamId, "Could not connect:", "team-id starts with 'Could not connect:'")
expect(teamId, contains: "Apple Development team", "team-id explains the reason")
expect(teamId, contains: "Xcode", "team-id gives a next step")
for f in forbidden { expectNo(teamId, contains: f, "team-id has no '\(f)'") }

// --- xcodebuild / Command Line Tools ------------------------------------------
let xcodebuild = WDAErrorMessage.format("xcodebuild not found. Install Xcode, or run 'xcode-select --install' to install Command Line Tools.")
expect(xcodebuild, contains: "Xcode developer tools", "xcodebuild explains the reason")
expect(xcodebuild, contains: "App Store", "xcodebuild gives a next step")
for f in forbidden { expectNo(xcodebuild, contains: f, "xcodebuild has no '\(f)'") }

// --- Appium / driver not running ----------------------------------------------
let appium = WDAErrorMessage.format("Appium isn't running on port 4723. Start with: appium --port 4723")
expect(appium, contains: "automation driver", "appium explains the reason")
expect(appium, contains: "Restart CajunControl", "appium gives a next step")
for f in forbidden { expectNo(appium, contains: f, "appium has no '\(f)'") }

// --- WDA not installed --------------------------------------------------------
let wdaMissing = WDAErrorMessage.format("Failed to launch application com.cajun.wdarunner.xctrunner: The application is not installed")
expect(wdaMissing, contains: "WebDriverAgent isn't installed", "wda-missing explains the reason")
expect(wdaMissing, contains: "re-select the device", "wda-missing gives a next step")
for f in forbidden { expectNo(wdaMissing, contains: f, "wda-missing has no '\(f)'") }

// --- Raw/unknown errors keep the reason + generic hint ------------------------
let raw = WDAErrorMessage.format("SomeOtherWeirdFailure: bundle exploded")
expectPrefix(raw, "Could not connect:", "unknown error starts with 'Could not connect:'")
expect(raw, contains: "SomeOtherWeirdFailure", "unknown error keeps the concrete reason")
expect(raw, contains: "unlocked and trusted", "unknown error still gives a next step")
for f in forbidden { expectNo(raw, contains: f, "unknown error has no '\(f)'") }

// --- Empty message ------------------------------------------------------------
let empty = WDAErrorMessage.format("")
expect(empty, contains: "unlocked and trusted", "empty message gives a next step")
expectPrefix(empty, "Could not connect:", "empty message starts with 'Could not connect:'")

print("\n== WDAErrorMessage formatter: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
