# CajunControl

A macOS control plane for iOS simulators **and** real USB-connected devices. CajunControl
is a from-scratch replacement for **MobAI**: it drives an iOS device the way MobAI did —
screenshots, taps, swipes, typing, app launch/terminate, OCR-based text finding, and more —
but runs 100% locally on your Mac with no external service.

It ships two surfaces:

- **A native macOS app (SwiftUI)** — browse devices, watch a live screen, tap/swipe with
  the mouse, and trigger actions from a control panel.
- **A local HTTP API on `127.0.0.1:7070`** — scriptable from curl, Python, shell, or any
  automation framework. The bundled `cajunctl` CLI is a thin wrapper around it.

Everything goes through **simctl** (for simulators) and **Appium + WebDriverAgent** (for
real devices and gesture-level control on simulators). No Accessibility permission is
required and no mouse cursor is moved.

---

## Table of contents

1. [How it works](#how-it-works)
2. [Prerequisites](#prerequisites)
3. [Build](#build)
4. [Run](#run)
5. [Real device setup (one-time)](#real-device-setup-one-time)
6. [cajunctl CLI](#cajunctl-cli)
7. [Agent quickstart](#agent-quickstart)
8. [HTTP API reference](#http-api-reference)
9. [Troubleshooting](#troubleshooting)

---

## How it works

```
+----------------------+        +------------------------------------------+
|  CajunControl (app)  |        |  xcrun simctl          (simulators)       |
|                      |        |  Appium --port 4723    (both)             |
|  HTTP API :7070      |<------>|  WebDriverAgent (WDA)  (real devices)     |
+----------------------+        +------------------------------------------+
```

- **Simulators**: screenshots, app lists, pasteboard, location, privacy, status bar, push
  notifications, open URL, boot/shutdown all go through `xcrun simctl`. Gestures (tap,
  swipe, typing, element lookup) go through Appium + WDA.
- **Real devices**: a USB device is detected via `xcrun xctrace list devices`. Selecting it
  starts a WebDriverAgent session through Appium, which tunnels to the device over
  RemoteXPC. Screenshots and gestures then flow over the WDA session.
- **OCR**: Vision (`VNRecognizeTextRequest`) is used for `ocr`, `tap_text`, and finding text
  on screen when accessibility labels aren't available.
- **Appium auto-start**: if Appium isn't already running when the app launches, CajunControl
  tries to start it automatically (see [Appium not found](#appium-not-found-at-known-paths)).

The HTTP server binds to **loopback only** (`127.0.0.1:7070`) and is not exposed to the LAN.
It is unauthenticated by design, so keep it on your own machine.

---

## Prerequisites

### System

- **macOS 14.0+**
- **Xcode 15+** (with a downloaded iOS simulator runtime). Set the active developer dir:

  ```bash
  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
  ```

- **xcodegen** (to regenerate the Xcode project from `project.yml`):

  ```bash
  brew install xcodegen
  ```

### Appium

```bash
npm install -g appium
appium driver install xcuitest
```

Appium runs on port **4723**. CajunControl will auto-start it if it isn't running, but for
explicit control you can start it yourself in a terminal and leave it running:

```bash
appium --port 4723
```

### A booted simulator

Boot a simulator before starting (or boot it from the app's device list):

```bash
xcrun simctl boot <UDID>        # e.g. xcrun simctl boot "iPhone 17 Pro"
open -a Simulator               # optional: show the simulator window
```

List available simulators with `xcrun simctl list devices`.

---

## Build

Generate the project, then build the macOS app:

```bash
xcodegen generate
xcodebuild -scheme CajunControl -destination 'platform=macOS' build
```

Notes:

- `xcodegen generate` must be re-run if `project.yml` changes.
- The built app lands in the DerivedData build products directory. To find it:

  ```bash
  xcodebuild -scheme CajunControl -showBuildSettings \
    | grep -E '(^| )BUILT_PRODUCTS_DIR|FULL_PRODUCT_NAME'
  ```

Alternatively, open the generated project and build/run from Xcode:

```bash
open CajunControl.xcodeproj
```

---

## Run

Launch the built app:

```bash
open "$(xcodebuild -scheme CajunControl -showBuildSettings \
  | awk '/ BUILT_PRODUCTS_DIR =/{print $3}')/CajunControl.app"
```

On first launch the app:

1. Ensures Appium is running on `127.0.0.1:4723`.
2. Refreshes the device list (simulators + real USB devices).
3. Starts the HTTP API on `127.0.0.1:7070`.

Verify the server is up:

```bash
curl -s http://127.0.0.1:7070/status
```

```json
{"appium_running":true,"devices_total":2,"devices_booted":1,"wda_sessions":0}
```

You can use the app's UI, or drive everything from the API — see
[cajunctl CLI](#cajunctl-cli) and [HTTP API reference](#http-api-reference).

---

## Real device setup (one-time)

Real iPhones/iPads work over USB. Do this once per Mac (per device).

### 1. Appium + XCUITest driver

Already covered in [Prerequisites](#appium). Keep `appium --port 4723` running
(CajunControl auto-starts it if needed).

### 2. Plug in and trust

Connect the iPhone/iPad via USB. Unlock it and tap **Trust** when the dialog appears. On the
Mac, make sure the device is visible:

```bash
xcrun xctrace list devices
```

Real devices show as lines like `Tim's iPhone (iOS 26.6) (00008130-000C58820232001C)`.

### 3. Build WebDriverAgent once under your signing team

CajunControl auto-provisions WDA for you using your Apple Development signing identity and
team **`X7RD6R662C`**, but the first connection is much faster if WDA is already built for
the device. One-time manual build:

```bash
# Clone WDA if you don't have a build checkout yet
git clone https://github.com/appium/WebDriverAgent.git
cd WebDriverAgent

xcodebuild -project WebDriverAgent.xcodeproj \
  -scheme WebDriverAgentRunner \
  -destination "id=<DEVICE_UDID>" \
  -configuration Debug \
  DEVELOPMENT_TEAM=X7RD6R662C \
  CODE_SIGN_STYLE=Automatic \
  build
```

When CajunControl connects to a real device it opens an Appium session with:

- **Bundle ID:** `com.facebook.WebDriverAgentRunner.xctrunner` (the runner installed on the phone; the driver owns the launch — never `xcrun devicectl device process launch` by hand, it races the driver and crashes WDA on iOS 26)
- **Capabilities:** `usePreinstalledWDA: true`, `updatedWDABundleId: com.facebook.WebDriverAgentRunner.xctrunner`, `wdaLaunchTimeout: 120000`, `wdaConnectionTimeout: 120000`, `xcodeOrgId`, `xcodeSigningId`
- WDA is launched over the Appium tunnel (on iOS 26 create it first with `sudo appium driver run xcuitest tunnel-creation -- --udid <UDID> --tunnel-registry-port 43000`)

`usePreinstalledWDA` is the capability that stops the per-session reinstall: Appium
launches the runner already on the phone (via `devicectl`) and never runs `xcodebuild`
to build or install WDA. The `updatedWDABundleId` makes sure Appium targets the
exact installed bundle id instead of falling back to the default
`com.facebook.WebDriverAgentRunner` (which would make Appium uninstall and rebuild
the real one on every device selection).

> **Note:** `allowProvisioningUpdates` is deliberately **not** set in CajunControl — on
> Xcode 26 it makes `xcodebuild` hang. Install WDA once (above) and let CajunControl use
> the preinstalled runner.

### 4. Connect

Launch CajunControl. The real device appears in the device list with state **Booted**
(real devices are always "booted"). Selecting it starts the WDA session automatically;
first connection can take ~30s while WDA builds/launches. Screenshots, taps, swipes,
app launch/terminate, and OCR all work over the WDA session afterward.

### Real device vs simulator differences

| Capability                  | Simulator      | Real device       |
| --------------------------- | -------------- | ----------------- |
| Gestures (tap/swipe/type…)  | Via Appium+WDA | Via Appium+WDA    |
| Screenshots                 | `simctl io`    | WDA (fast) / MJPEG fallback |
| App launch/terminate        | `simctl`       | WDA               |
| Boot/shutdown buttons       | Yes            | Hidden (N/A)      |
| Hardware keys               | `home`, `lock` | `home`, `volumeup`, `volumedown`, `lock`, `action`, `camera` |
| App list (`/apps`)          | `simctl listapps` | WDA (may return 501 on some builds) |

---

## cajunctl CLI

`cajunctl` is a zero-dependency bash wrapper around the HTTP API. Installation is just
making it executable:

```bash
chmod +x cajunctl
```

Target a specific device with the `CAJUN_DEVICE` environment variable (defaults to the
first booted simulator, else the first real device):

```bash
export CAJUN_DEVICE=<UDID>
```

| Command | Description | Example |
| ------- | ----------- | ------- |
| `devices` | List devices (`[REAL]`/`[SIM]`, name, state, UDID) | `./cajunctl devices` |
| `status` | Server + Appium + device summary | `./cajunctl status` |
| `version` | API version | `./cajunctl version` |
| `screenshot [file]` | Save screenshot (default `/tmp/screenshot.png`) | `./cajunctl screenshot /tmp/s.png` |
| `tap x y` | Tap at coordinates | `./cajunctl tap 100 200` |
| `double_tap x y` | Double-tap | `./cajunctl double_tap 100 200` |
| `long_press x y [ms]` | Long press (default 1000ms) | `./cajunctl long_press 100 200 1500` |
| `swipe fx fy tx ty [ms]` | Swipe from (fx,fy) to (tx,ty), default 300ms | `./cajunctl swipe 100 500 300 500` |
| `scroll direction` | Scroll the screen (up/down/left/right, default down) | `./cajunctl scroll down` |
| `pinch x y scale` | Two-finger pinch (scale < 1 zooms out) | `./cajunctl pinch 195 422 0.5` |
| `type text` | Type text into the focused field | `./cajunctl type "hello world"` |
| `tap_element text` | Find element by label and tap its center | `./cajunctl tap_element "Settings"` |
| `tap_text text` | OCR-find text on screen and tap it | `./cajunctl tap_text "Sign In"` |
| `find_text text` | OCR-find text, return coords without tapping | `./cajunctl find_text "Submit"` |
| `home` | Press the home button | `./cajunctl home` |
| `shake` | Shake the device | `./cajunctl shake` |
| `alert accept\|deny\|dismiss` | Handle a system alert | `./cajunctl alert accept` |
| `press_key key` | Press hardware key (home, volumeup, volumedown, power) | `./cajunctl press_key home` |
| `orientation value` | Set device orientation (portrait, landscape, ...) | `./cajunctl orientation landscape` |
| `privacy action service bundle_id` | Grant/revoke/reset a privacy service | `./cajunctl privacy grant camera com.apple.mobilesafari` |
| `keyboard key` | Press a special keyboard key (return, tab, delete, escape) | `./cajunctl keyboard return` |
| `keyboard/dismiss` | Dismiss the software keyboard | `./cajunctl keyboard/dismiss` |
| `sleep <ms>` | Sleep locally (no server call) | `./cajunctl sleep 1500` |
| `launch bundle_id` | Launch an app | `./cajunctl launch com.apple.mobilesafari` |
| `kill bundle_id` | Terminate an app | `./cajunctl kill com.apple.mobilesafari` |
| `install [path]` | Install an app. Real device → `xcrun devicectl device install app`; no path → newest iphoneos `.app` in DerivedData | `./cajunctl install` or `./cajunctl install /tmp/MyApp.app` |
| `install-wda [udid]` | One-time WDA provisioning for a device: clone WebDriverAgent (if missing), build `WebDriverAgentRunner` for it, install. Real iPhones need this before the first session | `./cajunctl install-wda` |
| `uninstall bundle_id` | Uninstall an app from a simulator | `./cajunctl uninstall com.example.app` |
| `ocr` | Return all OCR text found on screen | `./cajunctl ocr` |
| `ui_tree` | Print the accessibility XML tree | `./cajunctl ui_tree` |
| `open_url url` | Open a URL | `./cajunctl open_url "https://example.com"` |
| `location lat lon` | Simulate location | `./cajunctl location 37.33 -122.03` |
| `pasteboard [text]` | Read (no arg) or set clipboard text | `./cajunctl pasteboard "copied"` |
| `assert_exists text [ms]` | Wait for text to appear (default 5000ms) | `./cajunctl assert_exists "OK"` |
| `assert_gone text [ms]` | Wait for text to disappear (default 3000ms) | `./cajunctl assert_gone "Loading"` |
| `wait_stable` | Wait for the screen to stop changing (5s) | `./cajunctl wait_stable` |
| `scroll_to text [direction]` | Scroll until text is visible | `./cajunctl scroll_to "Wi-Fi" down` |
| `find text` | Find element bounds by label | `./cajunctl find "Submit"` |
| `battery` | Battery level/state via WDA | `./cajunctl battery` |
| `screen_size` | Logical screen dimensions | `./cajunctl screen_size` |
| `status_bar` | Override status bar for screenshots | `./cajunctl status_bar` |
| `push bundle [msg]` | Send a test push notification | `./cajunctl push com.example.app "Hello"` |
| `device` | Device info | `./cajunctl device` |

Examples:

```bash
./cajunctl devices
./cajunctl launch com.apple.mobilesafari
./cajunctl open_url "https://example.com"
./cajunctl wait_stable
./cajunctl screenshot /tmp/home.png
./cajunctl tap_text "Allow"
```

---

## Agent quickstart

The 10 commands an AI agent reaches for most. Run `./cajunctl devices` first to confirm
what's available, then use this loop: look → decide → act → verify.

```bash
# 1. See what's connected (before anything else)
./cajunctl devices

# 2. Look at the screen — screenshot is the agent's "eyes"
./cajunctl screenshot /tmp/step1.png

# 3. Read the text on screen when the UI tree is empty (lazy-loaded views, custom-drawn)
./cajunctl ocr

# 4. Tap something by its visible text (OCR fallback when there's no accessibility label)
./cajunctl tap_text "Sign In"

# 5. Tap an accessibility element by label (prefer this over tap_text when it works)
./cajunctl tap_element "Get Started"

# 6. Type into the focused field
./cajunctl type "testuser@example.com"

# 7. Wait for the app to finish loading before interacting (gates flaky timing)
./cajunctl assert_exists "Welcome" 8000

# 8. Confirm the screen stopped animating before screenshotting for evidence
./cajunctl wait_stable

# 9. Launch or switch to an app by bundle ID
./cajunctl launch com.apple.Preferences

# 10. Verify the result and capture proof
./cajunctl assert_gone "Loading..."
./cajunctl screenshot /tmp/result.png
```

Conventions agents should follow:

- **Target device:** export `CAJUN_DEVICE=<UDID>` to pin a specific phone/simulator; the
  default picks the first booted simulator, else the first real device.
- **Wait before asserting:** after a tap/navigation, always `assert_exists` or
  `wait_stable` before reading the screen — UI is async.
- **Prefer `tap_element` → `tap_text` → `tap x y`** in that order. Coordinates are a
  last resort (they break on rotation and device size differences).
- **`find_text` vs `tap_text`:** use `find_text` when you need a location without acting
  on it (e.g. check a label spelling first), `tap_text` when you want to tap.
- **Screenshot for evidence:** capture `/tmp/cajun_screenshot.png` after each significant
  step so failures are debuggable.

---

## HTTP API reference

- **Base URL:** `http://127.0.0.1:7070`
- **Content type:** `application/json` for request/response bodies (screenshot returns a
  binary image).
- **Auth:** none. The server binds to loopback only.
- **Device addressing:** `{udid}` is the device identifier from `GET /devices`. Real device
  UDIDs are long hex strings (e.g. `00008130-000C58820232001C`); simulator UDIDs are UUIDs
  (e.g. `4B8F3B2B-9E2C-4B2C-9B2C-2B8F3B2B9E2C`).

Set a device variable once for the examples below:

```bash
UDID=$(curl -s http://127.0.0.1:7070/devices | python3 -c \
  "import json,sys; print(json.load(sys.stdin)[0]['udid'])")
```

### Server

#### `GET /status`
Server, Appium, and device summary.

```bash
curl -s http://127.0.0.1:7070/status
```

```json
{"appium_running":true,"devices_total":2,"devices_booted":1,"wda_sessions":1}
```

#### `GET /version`
API version string.

```bash
curl -s http://127.0.0.1:7070/version
```

```json
{"version":"1.0.0","api":"cajuncontrol"}
```

#### `GET /devices`
All devices (simulators + real), real devices first. Refreshes the device list first.

```bash
curl -s http://127.0.0.1:7070/devices
```

```json
[
  {
    "udid": "00008130-000C58820232001C",
    "name": "Tim's iPhone",
    "state": "Booted",
    "runtime": "iOS 26.6",
    "isSimulator": false,
    "osVersion": "iOS 26.6"
  },
  {
    "udid": "4B8F3B2B-9E2C-4B2C-9B2C-2B8F3B2B9E2C",
    "name": "iPhone 17 Pro",
    "state": "Shutdown",
    "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-26-0",
    "isSimulator": true,
    "osVersion": "iOS 26.0"
  }
]
```

### Device state (simulators)

#### `POST /devices/{udid}/boot`
Boot a simulator.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/boot
```

```json
{"success":true}
```

#### `POST /devices/{udid}/shutdown`
Shut down a simulator.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/shutdown
```

```json
{"success":true}
```

### Screen, gestures & input

#### `GET /devices/{udid}/screenshot`
Return a PNG (simulators, or WDA PNG) or JPEG (MJPEG fallback) image.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/screenshot -o screen.png
file screen.png
```

#### `GET /devices/{udid}/screenshot/stream`
Not implemented — returns `501`. Poll `GET /screenshot` instead.

```json
{"error":"MJPEG streaming not implemented — poll GET /screenshot instead"}
```

#### `GET /devices/{udid}/screenshot/diff`
Animation/motion detector: takes two screenshots ~500ms apart and reports how much the
screen changed between them. Useful for detecting spinners, transitions, or settling.
`stable` is `true` when the diff is below `2.0%`.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/screenshot/diff
```

```json
{"diff_percent": 0.3, "stable": true}
```

#### `POST /devices/{udid}/tap`
Tap at pixel/logical coordinates. Accepts integer or float (truncated).

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/tap \
  -H 'Content-Type: application/json' -d '{"x":100,"y":200}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/double_tap`
Double-tap at coordinates.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/double_tap \
  -H 'Content-Type: application/json' -d '{"x":100,"y":200}'
```

#### `POST /devices/{udid}/long_press`
Press and hold. `duration_ms` defaults to `1000`.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/long_press \
  -H 'Content-Type: application/json' -d '{"x":100,"y":200,"duration_ms":1500}'
```

#### `POST /devices/{udid}/swipe`
Swipe from one point to another. `duration_ms` defaults to `300`.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/swipe \
  -H 'Content-Type: application/json' \
  -d '{"from_x":100,"from_y":500,"to_x":300,"to_y":500,"duration_ms":400}'
```

#### `POST /devices/{udid}/pinch`
Two-finger pinch centered at (x,y). `scale < 1` pinches in (zoom out), `scale > 1` spreads
(zoom in).

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/pinch \
  -H 'Content-Type: application/json' -d '{"x":195,"y":422,"scale":0.5}'
```

#### `POST /devices/{udid}/type`
Type text into the focused element.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/type \
  -H 'Content-Type: application/json' -d '{"text":"hello world"}'
```

#### `POST /devices/{udid}/press_key`
Press a hardware key. Supported names: `home`, `volumeup`, `volumedown` (real devices only),
`power`/`lock` (maps to `mobile: lock`), `action`, `camera`.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/press_key \
  -H 'Content-Type: application/json' -d '{"key":"home"}'
```

#### `POST /devices/{udid}/orientation`
Set device orientation. Values: `portrait`, `landscape`, `landscape_left`,
`landscape_right`, `portrait_upside_down`.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/orientation \
  -H 'Content-Type: application/json' -d '{"orientation":"portrait"}'
```

#### `POST /devices/{udid}/home`
Press the home button (same as `press_key` with `home`).

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/home -H 'Content-Type: application/json' -d '{}'
```

#### `POST /devices/{udid}/shake`
Shake the device (via WDA `mobile: shake`). Use to trigger iOS shake-to-undo or similar.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/shake -H 'Content-Type: application/json' -d '{}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/keyboard/dismiss`
Dismiss the software keyboard.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/keyboard/dismiss
```

#### `POST /devices/{udid}/keyboard`
Press a special keyboard key. Supported keys: `return`/`enter`, `tab`, `delete`, `escape`.
Maps each key to its WebDriver unicode code point and types it into the focused field.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/keyboard \
  -H 'Content-Type: application/json' -d '{"key":"return"}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/alert/{accept|deny|dismiss}`
Handle a system alert. `accept` taps "OK", `deny` taps "Don't Allow", `dismiss` taps the
default button. Taps only if the button is found; safe to call when no alert is present.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/alert/accept
```

```json
{"success":true}
```

### Elements, UI tree & assertions

#### `GET /devices/{udid}/ui_tree`
The XML accessibility tree (via WDA `source`).

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/ui_tree
```

```json
{"value":"<AppiumAUT>...</AppiumAUT>"}
```

#### `GET /devices/{udid}/element`
Find an element by label/text and return its bounding box. Uses partial, case-insensitive
matching. (Note: this is a GET with a JSON body.)

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/element \
  -H 'Content-Type: application/json' -d '{"text":"Settings"}'
```

```json
{"found":true,"x":195,"y":844,"width":390,"height":120}
```

Not found:

```json
{"found":false}
```

#### `POST /devices/{udid}/tap_element`
Find an element by label and tap its center. `404` if not found.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/tap_element \
  -H 'Content-Type: application/json' -d '{"text":"Settings"}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/scroll_to`
Scroll until an element with the given text is visible, then return its coords. `direction`
defaults to `down`; options: `up`, `down`, `left`, `right`. Uses relative (40%-of-screen)
scroll steps so it works on any device size.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/scroll_to \
  -H 'Content-Type: application/json' -d '{"text":"Wi-Fi","direction":"down"}'
```

```json
{"success":true,"x":195,"y":300}
```

Not found:

```json
{"error":"element not found"}
```

#### `POST /devices/{udid}/scroll`
Scroll the screen by a fixed amount in a direction. `direction` options: `up`, `down`,
`left`, `right`. Convenience for "keep scrolling until you find it" loops.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/scroll \
  -H 'Content-Type: application/json' -d '{"direction":"down"}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/assert_exists`
Poll for an element with the given text until found or `timeout_ms` (default `5000`)
elapses. Returns its coords.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/assert_exists \
  -H 'Content-Type: application/json' -d '{"text":"OK","timeout_ms":5000}'
```

```json
{"success":true,"x":195,"y":700}
```

Timed out:

```json
{"error":"element not found within timeout"}
```

If WDA itself fails (Appium down, session dead, network error), the request returns
`500` with the underlying error instead of `404` — only a genuine timeout maps to
`404`.

#### `POST /devices/{udid}/assert_not_exists`
Poll until the element is gone or `timeout_ms` (default `3000`) elapses.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/assert_not_exists \
  -H 'Content-Type: application/json' -d '{"text":"Loading","timeout_ms":3000}'
```

```json
{"success":true}
```

Still present after timeout (`409 Conflict`):

```json
{"error":"element still present"}
```

If WDA itself fails (Appium down, session dead, network error), the request returns
`500` with the underlying error rather than `409` — only the actual assertion
result maps to `409`/`404`.

### OCR

#### `POST /devices/{udid}/ocr`
Run Vision OCR over the current screen. Returns every recognized text box in device logical
coordinates, with confidence.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/ocr
```

```json
[
  {"text":"Sign In","x":50,"y":400,"width":120,"height":40,"confidence":0.98},
  {"text":"Continue as Guest","x":50,"y":460,"width":200,"height":40,"confidence":0.91}
]
```

#### `POST /devices/{udid}/tap_text`
OCR-find text on screen and tap it. Useful when an element has no accessibility label.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/tap_text \
  -H 'Content-Type: application/json' -d '{"text":"Sign In"}'
```

```json
{"success":true}
```

Not found (`404`):

```json
{"error":"text not found on screen"}
```

#### `POST /devices/{udid}/find_text`
OCR-find text on screen and return its center coordinates **without** tapping. Returns the
matched text too, which is handy for verifying spelling/casing before acting on it.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/find_text \
  -H 'Content-Type: application/json' -d '{"text":"Submit"}'
```

```json
{"found":true,"x":196,"y":600,"matched":"Submit"}
```

Not found:

```json
{"found":false}
```

#### `POST /devices/{udid}/wait_stable`
Wait for the screen to stop changing. Compares screenshots until the pixel difference drops
below `threshold_percent` (default `2.0`) or `timeout_ms` (default `5000`) elapses.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/wait_stable \
  -H 'Content-Type: application/json' -d '{"timeout_ms":3000,"threshold_percent":2.0}'
```

```json
{"stable":true,"success":true,"note":"heuristic based on PNG byte comparison"}
```

Fails with `500` if no screenshot could be captured (WDA/simctl down).

### Apps

#### `GET /devices/{udid}/apps`
List installed apps.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/apps
```

```json
[
  {"bundleId":"com.apple.mobilesafari","name":"Safari"},
  {"bundleId":"com.apple.Preferences","name":"Settings"}
]
```

Real devices may return `501` if WDA app listing isn't available on the installed build.

#### `POST /devices/{udid}/app/launch`
Launch an app by bundle ID (real devices via WDA).

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/app/launch \
  -H 'Content-Type: application/json' -d '{"bundle_id":"com.apple.mobilesafari"}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/app/kill`
Terminate an app by bundle ID.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/app/kill \
  -H 'Content-Type: application/json' -d '{"bundle_id":"com.apple.mobilesafari"}'
```

```json
{"success":true}
```

#### `POST /devices/{udid}/app/install`
Install an app (.app/.ipa) on a simulator by filesystem path. Simulator-only —
the `cajunctl install` CLI routes **real devices** through
`xcrun devicectl device install app --device $UDID <path>` instead.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/app/install \
  -H 'Content-Type: application/json' -d '{"path":"/tmp/MyApp.app"}'
```

```json
{"success":true}
```

`400` if `path` is missing; `500` if simctl install fails (real devices are not supported — use `cajunctl install`, which falls back to devicectl).

#### `POST /devices/{udid}/app/uninstall`
Uninstall an app from a simulator by bundle ID.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/app/uninstall \
  -H 'Content-Type: application/json' -d '{"bundleId":"com.example.app"}'
```

```json
{"success":true}
```

`400` if `bundleId` is missing; `500` if simctl uninstall fails.

#### `POST /devices/{udid}/record/start`
Start recording the simulator screen to a `.mov` file. The output path is optional —
defaults to `<TMPDIR>/cajun_record_<udid>.mov`. If a recording is already active for
the device, it is stopped first.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/record/start \
  -H 'Content-Type: application/json' -d '{"path":"/tmp/cajun_record.mov"}'
```

```json
{"success":true,"path":"/tmp/cajun_record.mov","pid":12345}
```

#### `POST /devices/{udid}/record/stop`
Stop the active screen recording (if any) and finalize the `.mov` file.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/record/stop \
  -H 'Content-Type: application/json' -d '{}'
```

```json
{"success":true}
```

`404` if no recording is active.

### Device info & diagnostics

#### `GET /devices/{udid}/info`
Device metadata.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/info
```

```json
{
  "name": "iPhone 17 Pro",
  "udid": "4B8F3B2B-9E2C-4B2C-9B2C-2B8F3B2B9E2C",
  "state": "Booted",
  "os_version": "iOS 26.0",
  "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-26-0"
}
```

`404` if the UDID isn't in the device list.

#### `GET /devices/{udid}/wda_status`
Whether a live WDA session is cached for this device.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/wda_status
```

```json
{"ready":true,"udid":"4B8F3B2B-9E2C-4B2C-9B2C-2B8F3B2B9E2C"}
```

#### `GET /devices/{udid}/screen_size`
Logical screen size in points.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/screen_size
```

```json
{"width":390,"height":844,"success":true}
```

#### `GET /devices/{udid}/battery`
Battery info via WDA `mobile: batteryInfo`. `state`: `1` = unplugged, `2` = charging,
`3` = full. Falls back to `{"level":-1,"state":0}` on failure.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/battery
```

```json
{"level":0.85,"state":2}
```

### Simulator-specific automation

These use `xcrun simctl` and work on **simulators** only.

#### `POST /devices/{udid}/open_url`
Open a URL (deep link).

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/open_url \
  -H 'Content-Type: application/json' -d '{"url":"https://example.com"}'
```

#### `POST /devices/{udid}/location`
Simulate the device location.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/location \
  -H 'Content-Type: application/json' -d '{"lat":37.33,"lon":-122.03}'
```

#### `DELETE /devices/{udid}/location`
Clear the simulated location.

```bash
curl -s -X DELETE http://127.0.0.1:7070/devices/$UDID/location
```

#### `GET /devices/{udid}/pasteboard`
Read clipboard text. Also available as `GET /devices/{udid}/clipboard`.

```bash
curl -s http://127.0.0.1:7070/devices/$UDID/pasteboard
```

```json
{"text":"copied text"}
```

#### `POST /devices/{udid}/pasteboard`
Write clipboard text. Also available as `POST /devices/{udid}/clipboard`.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/pasteboard \
  -H 'Content-Type: application/json' -d '{"text":"copied text"}'
```

#### `POST /devices/{udid}/push`
Simulate a push notification (APNs payload for `bundle_id`).

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/push \
  -H 'Content-Type: application/json' \
  -d '{"bundle_id":"com.example.app","payload":{"aps":{"alert":"Hello"}}}'
```

#### `POST /devices/{udid}/privacy`
Grant/revoke/reset a privacy service for an app. `action`: `grant`, `revoke`, `reset`.
`service` options: `camera`, `microphone`, `photos`, `location`, `contacts`, `calendar`,
`reminders`, `bluetooth`, `network`, `speech`, `notifications`.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/privacy \
  -H 'Content-Type: application/json' \
  -d '{"action":"grant","service":"camera","bundle_id":"com.example.app"}'
```

#### `POST /devices/{udid}/status_bar`
Override the status bar for screenshots. All fields optional.

```bash
curl -s -X POST http://127.0.0.1:7070/devices/$UDID/status_bar \
  -H 'Content-Type: application/json' \
  -d '{"time":"9:41","battery_state":"charging","battery_level":75,"wifi_bars":3}'
```

#### `DELETE /devices/{udid}/status_bar`
Restore the default status bar.

```bash
curl -s -X DELETE http://127.0.0.1:7070/devices/$UDID/status_bar
```

### Error handling

Common status codes:

| Status | Meaning |
| ------ | ------- |
| `200` | Success |
| `400` | Missing/invalid request body (e.g. `{"error":"missing x,y"}`) |
| `404` | Route not found, device not found, or element not found |
| `409` | `assert_not_exists` failed — element still present |
| `500` | Operation failed (WDA/simctl error) |
| `501` | Not implemented (e.g. `/screenshot/stream`, real-device `/apps`) |
| `503` | Service not ready (e.g. no screenshot available) |

---

## Troubleshooting

### Appium not running / WDA session creation failed

Gestures on both simulators and real devices need Appium on `127.0.0.1:4723`. If you see
errors like `Appium not running on port 4723` or a failed session:

```bash
# Check Appium is up
curl -s http://127.0.0.1:4723/status

# If not, start it
appium --port 4723
```

The app auto-starts Appium with logs at `/tmp/cajuncontrol-appium.log`:

```bash
tail -f /tmp/cajuncontrol-appium.log
```

### Appium not found at known paths

When auto-starting, CajunControl looks for the `appium` binary in:
`/opt/homebrew/bin`, `/usr/local/bin`, and nvm/volta/asdf shims. If Appium is installed
elsewhere, either add a symlink or start Appium yourself before launching the app:

```bash
ln -s "$(which appium)" /usr/local/bin/appium
```

### WDA session creation failed on a real device

- First connection takes ~30s while WDA builds/launches — be patient.
- Trust the computer on the device when prompted.
- Check signing: team `X7RD6R662C` with an **Apple Development** certificate must be
  configured and the device must be enrolled/registered for development.
- Pre-build WDA once (see [Real device setup](#real-device-setup-one-time)) to avoid
  slow auto-provisioning.
- Do **not** re-enable `allowProvisioningUpdates` — on Xcode 26 it hangs `xcodebuild`.

### Screenshot fails

- Simulator: make sure the simulator is booted (`xcrun simctl list devices | grep Booted`).
- Real device: the WDA session may be dead. Selecting the device again recreates it;
  check `GET /devices/{udid}/wda_status`.

### `/screenshot/stream` returns 501

MJPEG streaming isn't implemented. Poll `GET /screenshot` instead.

### Hardware keys don't work

Simulators only support `home` and `lock`. `volumeup`/`volumedown` work on **real devices**
only.

### `/apps` on a real device returns 501

WDA app listing isn't available in this build combination. Use
`xcrun devicectl device info files` instead.

### Port 7070 already in use

Another CajunControl instance may be running:

```bash
lsof -i :7070
```

### simctl errors ("Unable to find device", "runtime not available")

Make sure Xcode is selected and a simulator runtime is downloaded:

```bash
xcode-select -p
xcrun simctl list devices
```

### The app never shows the server as running

The API only binds once the listener is ready. Check `curl -s http://127.0.0.1:7070/status`.
If the port is taken by another process, stop it and relaunch.

---

## Development

- The Xcode project is generated from `project.yml` — don't edit `CajunControl.xcodeproj`
  by hand; run `xcodegen generate`.
- Sources layout:

  ```
  Sources/
    App/          SwiftUI app entry point + app model
    Core/         simctl, Appium, WDA, OCR controllers
    Models/       Device + app models
    Server/       LocalHTTPServer (the HTTP API)
    Views/        SwiftUI views
  ```
