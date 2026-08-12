# CajunControl

## Prerequisites
1. Install Appium: `npm install -g appium`
2. Install xcuitest driver: `appium driver install xcuitest`
3. Start Appium: `appium --port 4723` (keep running while using CajunControl)
4. Boot a simulator: `xcrun simctl boot <UDID>`

## Running CajunControl
- Open CajunControl.xcodeproj, build, run
- OR: `xcodegen generate && xcodebuild -scheme CajunControl -destination 'platform=macOS' build`
- HTTP API available on localhost:7070
