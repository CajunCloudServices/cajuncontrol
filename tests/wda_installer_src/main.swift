// Behavioral tests for the WDAInstaller progress classifier — validates that
// real xcodebuild/devicectl output lines map to the "Compiling… / Signing… /
// Installing…" steps the app shows during an in-app WDA install, and that the
// display text uses those exact strings.
//
// Compiled + run by tests/wda_installer_test.sh (requires macOS swiftc).
import Foundation

var passed = 0
var failed = 0

func expect(_ phase: WDAInstallPhase?, from line: String, _ label: String) {
    let got = WDAInstaller.classify(line)
    if got == phase {
        passed += 1
        print("PASS: \(label)")
    } else {
        failed += 1
        print("FAIL: \(label)\n  line:     \(line)\n  expected: \(String(describing: phase))\n  got:      \(String(describing: got))")
    }
}

func expectText(_ phase: WDAInstallPhase, _ text: String, _ label: String) {
    if phase.displayText == text {
        passed += 1
        print("PASS: \(label)")
    } else {
        failed += 1
        print("FAIL: \(label) — expected \"\(text)\", got \"\(phase.displayText)\"")
    }
}

// --- Compiling steps ---------------------------------------------------------
expect(.compiling,
       from: "CompileC /Users/dev/Library/Developer/Xcode/DerivedData/WDA/build/.../WDAClient.m normal arm64 objective-c com.apple.compilers.llvm.clang.1_0.compiler",
       "CompileC → Compiling…")
expect(.compiling,
       from: "SwiftCompile normal arm64 Compiling Sources/FBConfiguration.mm",
       "SwiftCompile → Compiling…")
expect(.compiling,
       from: "PhaseScriptExecution Run Script /path/WebDriverAgent.build/Script-xxx.sh",
       "PhaseScriptExecution → Compiling…")
expect(.compiling,
       from: "CompileXIB /path/Resources/LaunchScreen.xib",
       "CompileXIB → Compiling…")
expect(.compiling,
       from: "ProcessInfoPlistFile /path/WebDriverAgentRunner-Runner.app/Info.plist /path/Info.plist",
       "ProcessInfoPlistFile → Compiling…")
expect(.compiling,
       from: "Ld /path/WebDriverAgentRunner normal arm64",
       "Ld → Compiling…")

// --- Signing steps -----------------------------------------------------------
expect(.signing,
       from: "CodeSign /path/WebDriverAgentRunner-Runner.app",
       "CodeSign → Signing…")
expect(.signing,
       from: "Signing Identity:     \"Apple Development: Lajic Pajam (ABCDE12345)\"",
       "Signing Identity → Signing…")

// --- Success marker is noise, not a phase ------------------------------------
expect(nil, from: "** BUILD SUCCEEDED **", "BUILD SUCCEEDED → no phase")

// --- Failures ----------------------------------------------------------------
expect(.failed("error: Signing certificate is not installed"),
       from: "error: Signing certificate is not installed",
       "error: → failed step")
expect(.failed("** BUILD FAILED **"),
       from: "** BUILD FAILED **",
       "BUILD FAILED → failed step")

// --- Noise -------------------------------------------------------------------
expect(nil, from: "Build settings from command line:", "settings noise → nil")
expect(nil, from: "    ", "whitespace-only → nil")
expect(nil, from: "", "empty → nil")

// --- displayText mapping -----------------------------------------------------
expectText(.preparing, "Preparing…", "Preparing… display text")
expectText(.compiling, "Compiling…", "Compiling… display text")
expectText(.signing, "Signing…", "Signing… display text")
expectText(.installing, "Installing…", "Installing… display text")
expectText(.done, "Done", "Done display text")

print("\n== WDAInstaller classifier: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
