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

## Real device setup
1. Install Appium + XCUITest driver (see Prerequisites) and keep `appium --port 4723` running.
2. Plug in the iPhone/iPad via USB and trust the computer when prompted.
3. Launch CajunControl. Real USB devices appear in the device list (state: Booted).
   Simulators and real devices both go through Appium on localhost:4723 (RemoteXPC tunnel).
4. Selecting a real device starts WebDriverAgent automatically. First connection takes
   ~30s while WDA builds/launches. CajunControl auto-provisions the runner:
   - WDA bundle ID: `com.cajun.wdarunner` (built under team `X7RD6R662C`)
   - Uses `usePrebuiltWDA`, `allowProvisioningUpdates`, and `allowProvisioningDeviceRegistration`
   - WDA listens on the device's local port 8100
5. Screenshots and gestures (tap, swipe, home, volume keys, etc.) then work over the WDA session.
   Hardware volume keys (`volumeup`, `volumedown`) work on real devices only — simulators
   only support `home` (and the `lock` key, via `mobile: lock`).

## API Endpoints

```
GET  /status                                          → server + device summary
GET  /devices                                         → list all devices
GET  /devices/{id}/screenshot                         → PNG/JPEG screenshot
GET  /devices/{id}/ui_tree                            → XML accessibility tree
GET  /devices/{id}/element   {"text":"..."}           → find element coords
GET  /devices/{id}/apps                               → installed app list
GET  /devices/{id}/info                               → device info
GET  /devices/{id}/pasteboard                         → clipboard text

POST /devices/{id}/boot                               → boot simulator
POST /devices/{id}/shutdown                           → shutdown simulator
POST /devices/{id}/tap           {"x":100,"y":200}    → tap coordinate
POST /devices/{id}/double_tap    {"x":100,"y":200}    → double-tap
POST /devices/{id}/long_press    {"x":100,"y":200,"duration_ms":1000}
POST /devices/{id}/swipe         {"from_x":…,"from_y":…,"to_x":…,"to_y":…,"duration_ms":300}
POST /devices/{id}/pinch         {"x":…,"y":…,"scale":0.5}
POST /devices/{id}/type          {"text":"hello"}     → type text
POST /devices/{id}/press_key     {"key":"home"}       → hardware key
POST /devices/{id}/orientation   {"orientation":"portrait"}
POST /devices/{id}/tap_element   {"text":"Settings"}  → find+tap by label
POST /devices/{id}/scroll_to     {"text":"Wi-Fi","direction":"down"}
POST /devices/{id}/assert_exists {"text":"OK","timeout_ms":5000}
POST /devices/{id}/assert_not_exists {"text":"Loading","timeout_ms":3000}
POST /devices/{id}/ocr                                → OCR all text on screen
POST /devices/{id}/tap_text      {"text":"Sign In"}   → OCR-find+tap text
POST /devices/{id}/wait_stable   {"timeout_ms":3000}  → works on real devices
POST /devices/{id}/open_url      {"url":"https://…"}
POST /devices/{id}/location      {"lat":37.33,"lon":-122.03}
POST /devices/{id}/pasteboard    {"text":"hello"}
POST /devices/{id}/push          {"bundle_id":"…","payload":{…}}
POST /devices/{id}/privacy       {"action":"grant","service":"camera","bundle_id":"…"}
POST /devices/{id}/status_bar    {"time":"9:41","battery_state":"charging","battery_level":75}
POST /devices/{id}/app/launch    {"bundle_id":"…"}    → works on real devices via WDA
POST /devices/{id}/app/kill      {"bundle_id":"…"}    → works on real devices via WDA
POST /devices/{id}/home                               → press home button
POST /devices/{id}/keyboard/dismiss                   → dismiss software keyboard

DELETE /devices/{id}/location                         → clear simulated location
DELETE /devices/{id}/status_bar                       → restore default status bar
```

### Real device notes
- `tap`, `swipe`, `type`, `tap_element`, `scroll_to`, `assert_exists`, `wait_stable`,
  `home`, `double_tap`, `long_press`, `pinch`, `ocr`, `tap_text` all work on real devices.
- App launch/terminate (`app/launch`, `app/kill`) go through WDA on real devices.
- Boot/stop buttons are hidden (not applicable for real devices).
