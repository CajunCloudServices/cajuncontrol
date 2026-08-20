import Foundation

// Formats a WDA launch/connection failure for display directly in the app.
// Produces a short, human-readable message that states the concrete reason and
// the next in-app step — never a terminal command. Pure and deterministic so it
// can be unit-tested.
//
// Output format: "Could not connect: <reason>. <action>"
//
// e.g. "Could not connect: your iPhone isn't connected. Make sure your iPhone
// is unlocked and trusted."
enum WDAErrorMessage {

    // Maps a raw failure message (WDAError description, devicectl stderr,
    // Appium error, etc.) to a clear, self-contained message for the app UI.
    static func format(_ message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "Could not connect: the device didn't respond. Make sure your iPhone is unlocked and trusted, then try again."
        }
        let lower = trimmed.lowercased()

        if lower.contains("not connected") || lower.contains("unplugged")
            || lower.contains("unlock") || lower.contains("trust") {
            return "Could not connect: your iPhone isn't connected. Make sure your iPhone is unlocked and trusted — plug it in, unlock it, and tap “Trust” if prompted — then try again."
        }
        if lower.contains("team id") || lower.contains("team")
            || lower.contains("certificate") || lower.contains("signing") {
            return "Could not connect: no Apple Development team is set up. Add a Development certificate in Xcode → Settings → Accounts, then try again."
        }
        if lower.contains("xcodebuild") || lower.contains("command line tools") {
            return "Could not connect: Xcode developer tools aren't installed. Install Xcode from the App Store and open it once, then try again."
        }
        if lower.contains("appium") || lower.contains("session could not be created") {
            return "Could not connect: the automation driver isn't running. Restart CajunControl — it starts Appium automatically — then try again."
        }
        if lower.contains("webdriveragent") || lower.contains("wda")
            || lower.contains("xctrunner") || lower.contains("not installed")
            || lower.contains("bundle not found") {
            return "Could not connect: WebDriverAgent isn't installed on this device. Install it once, then re-select the device."
        }
        // Fallback: keep the concrete reason, but always end with the most
        // common fix so the user always has a next step.
        return "Could not connect: \(trimmed). Make sure your iPhone is unlocked and trusted, then try again."
    }
}
