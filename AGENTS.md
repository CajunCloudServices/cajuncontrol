# CajunControl — iOS Device Control API

HTTP API on `http://localhost:7070`. Controls iOS simulators and real iPhones.
CLI: `cajunctl <command>` (on PATH on this Mac).

## Real device startup (required every session)

For real iPhones (iOS 17+), run this BEFORE anything else. On iOS 26 the
correct order is to create the Appium tunnel FIRST (needs sudo, keep the
Terminal running), THEN start CajunControl:

```bash
sudo appium driver run xcuitest tunnel-creation -- --udid <UDID> --tunnel-registry-port 43000   # separate Terminal, keep running
cajuncontrol-start        # starts tunnel registry + Appium + opens app
```

If the phone still shows as not connected after ~30s, reconnect manually:

```bash
# 1. Kill stale port
lsof -ti:8100 | xargs kill -9 2>/dev/null

# 2. Forward the port
iproxy 8100:8100 -u YOUR_UDID &

# 3. Wait ~8s then verify
sleep 8 && cajunctl screenshot
```

**NEVER** run `xcrun devicectl device process launch` by hand — on iOS 26 it
races the Appium driver's own launch and crashes WDA. The driver owns the WDA
launch (`usePreinstalledWDA: true`).

**Key facts about real device connection:**
- Requires **appium-xcuitest-driver 12.5.0+** (12.3.2 doesn't support iOS 26)
- Requires the **RemoteXPC tunnel registry** to be running (`cajuncontrol-start` handles this)
- WDA bundle on this Mac: `com.facebook.WebDriverAgentRunner.xctrunner`
- Port forwarding via `iproxy` bridges device:8100 → localhost:8100
- Once connected, screenshot/tap/ocr work without an Appium session — CajunControl's API handles it directly

## Get started in 3 commands

```bash
cajunctl devices          # see what's available
cajunctl screenshot       # grab current screen → /tmp/cajun_screenshot.png  
cajunctl status           # confirm API is up
```

## Touch & input

```bash
cajunctl tap 200 400                    # tap at x=200, y=400
cajunctl tap_element "Sign In"          # find element by label, tap it
cajunctl tap_text "Forgot password"     # OCR-based tap (when UI tree is empty)
cajunctl type "hello@example.com"       # type into focused field
cajunctl swipe 200 600 200 200 300      # swipe from→to in 300ms
cajunctl scroll down                    # scroll screen down
cajunctl long_press 200 400 1000        # long press 1000ms
```

## Navigation

```bash
cajunctl home                           # press home button
cajunctl launch com.apple.Preferences  # open app by bundle ID
cajunctl kill   com.apple.Preferences  # close app
cajunctl open_url "myapp://screen"     # deep link / URL
```

## Waiting & assertions (essential for reliable flows)

```bash
cajunctl assert_exists "Welcome" 5000   # wait up to 5s; exits 0 if found, 1 if not
cajunctl assert_gone  "Loading..."      # wait for element to disappear
cajunctl wait_stable                    # wait until screen stops animating
cajunctl scroll_to "Privacy"           # scroll until element is visible
```

## Reading the screen

```bash
cajunctl screenshot      # → /tmp/cajun_screenshot.png (read it visually)
cajunctl ocr             # prints: "text  x  y" for every visible string
cajunctl find "Submit"   # → {"found":true,"x":196,"y":600,"width":120,"height":44}
cajunctl ui_tree         # full XML accessibility tree
```

## Coordinates

Simulator (default): **402 × 874** points. Real phone: **393 × 852** points.  
Run `cajunctl screen_size` for exact dimensions of current device.

## Devices

Default target = first booted simulator (else first real device). Override:

```bash
export CAJUN_DEVICE=00008130-000C58820232001C   # target real iPhone
cajunctl screenshot
```

| Device | UDID |
|--------|------|
| iPhone 17 Pro (simulator, booted) | `336627A3-C449-44C8-BC0D-7919BEA312C2` |
| Lajic Pajam iPhone 15 Pro (real) | `00008130-000C58820232001C` |

## Typical agent flow

```bash
cajunctl launch com.example.app
cajunctl assert_exists "Welcome" 10000
cajunctl tap_element "Get Started"
cajunctl type "testuser@example.com"
cajunctl tap_element "Continue"
cajunctl assert_exists "Dashboard" 8000
cajunctl screenshot    # visual confirm
```

## All commands

`screenshot` `tap x y` `tap_element text` `tap_text text` `type text`  
`swipe fx fy tx ty [ms]` `scroll direction` `long_press x y [ms]` `double_tap x y`  
`pinch x y scale` `press_key key` `orientation value` `home` `launch bundle` `kill bundle` `open_url url`  
`install [app.app]` `uninstall bundle` `install-wda`  — install with no path auto-finds the newest iphoneos `.app` in DerivedData; real devices install via `xcrun devicectl device install app --device $UDID <path>`
`assert_exists text [ms]` `assert_gone text [ms]` `wait_stable` `scroll_to text`  
`ocr` `find text` `ui_tree` `screen_size` `battery` `location lat lon`  
`pasteboard [text]` `status_bar` `push bundle [msg]` `shake` `privacy action service bundle_id`  
`keyboard key` `keyboard/dismiss` `sleep <ms>` `alert accept|deny|dismiss` `devices` `status` `version`

## HTTP API endpoints

All device actions are under `POST /devices/{udid}/<action>`. Auth is none (loopback-only listener on `127.0.0.1:7070`).

**Global (no device):**
- `GET /version`
- `GET /status`
- `GET /devices`

**Device lifecycle:**
- `POST /devices/{udid}/boot`
- `POST /devices/{udid}/shutdown`

**Screen capture:**
- `GET /devices/{udid}/screenshot` — PNG/JPEG bytes
- `GET /devices/{udid}/screenshot/diff` — `{"diff_percent", "stable"}` (animation detection)
- `GET /devices/{udid}/screenshot/stream` — not implemented (501)

**Reading the screen:**
- `GET /devices/{udid}/ui_tree` — XML accessibility tree
- `POST /devices/{udid}/ocr` — list of recognized elements
- `GET /devices/{udid}/element` — body `{"text"}` → coords (via UI tree)
- `POST /devices/{udid}/find_text` — body `{"text"}` → `{"found", x, y, matched}` (OCR-based)
- `POST /devices/{udid}/wait_stable` — waits for screen to stop animating

**Touch & input:**
- `POST /devices/{udid}/tap` — body `{"x", "y"}`
- `POST /devices/{udid}/double_tap` — body `{"x", "y"}`
- `POST /devices/{udid}/long_press` — body `{"x", "y", "duration_ms"?}`
- `POST /devices/{udid}/swipe` — body `{"from_x", "from_y", "to_x", "to_y", "duration_ms"?}`
- `POST /devices/{udid}/pinch` — body `{"x", "y", "scale"}`
- `POST /devices/{udid}/type` — body `{"text"}`
- `POST /devices/{udid}/press_key` — body `{"key"}`
- `POST /devices/{udid}/keyboard` — body `{"key"}` (keyboard key tap)
- `POST /devices/{udid}/keyboard/dismiss` — dismiss the keyboard
- `POST /devices/{udid}/orientation` — body `{"orientation"}`

**Elements & scrolling:**
- `POST /devices/{udid}/tap_element` — body `{"text"}` → 404 if not found
- `POST /devices/{udid}/tap_text` — body `{"text"}` (OCR-based tap)
- `POST /devices/{udid}/scroll` — body `{"direction"}` (up/down/left/right)
- `POST /devices/{udid}/scroll_to` — body `{"text", "direction"?}` → coords or 404
- `POST /devices/{udid}/assert_exists` — body `{"text", "timeout_ms"?}` → coords or 404
- `POST /devices/{udid}/assert_not_exists` — body `{"text", "timeout_ms"?}` → 409 if still present

**Apps & navigation:**
- `GET /devices/{udid}/apps` — installed apps
- `POST /devices/{udid}/app/launch` — body `{"bundle_id"}`
- `POST /devices/{udid}/app/kill` — body `{"bundle_id"}`
- `POST /devices/{udid}/home` — press home button
- `POST /devices/{udid}/open_url` — body `{"url"}` (deep link)
- `POST /devices/{udid}/shake` — shake device

**Device state:**
- `GET /devices/{udid}/info` — device info dict
- `GET /devices/{udid}/screen_size` — `{"width", "height"}`
- `GET /devices/{udid}/battery` — battery info dict
- `GET /devices/{udid}/wda_status` — WebDriverAgent readiness
- `POST /devices/{udid}/location` — body `{"lat", "lon"}`
- `DELETE /devices/{udid}/location` — clear simulated location
- `POST /devices/{udid}/status_bar` — body `{"time"?, "battery_state"?, "battery_level"?, "wifi_bars"?}`
- `DELETE /devices/{udid}/status_bar` — restore default status bar

**Misc:**
- `GET/POST /devices/{udid}/pasteboard` and `GET/POST /devices/{udid}/clipboard` — read/`{"text"}` set clipboard
- `POST /devices/{udid}/push` — body `{"bundle_id", "payload"}` (simulate push notification)
- `POST /devices/{udid}/privacy` — body `{"action", "service", "bundle_id"}` (reset privacy permission)
- `POST /devices/{udid}/alert/accept` | `/deny` | `/dismiss` — respond to system alert

## Troubleshooting

### Phone not showing in app / showing as "Shutdown"

`Shutdown` for a real device just means WDA isn't connected yet — the phone is detected but not active. Two causes:

**1. WDA not installed on device (first time)**
```bash
cajunctl install-wda          # builds + installs WDA on the phone (~60s)
# Then restart CajunControl and click the phone in the sidebar
```

**2. WDA installed but not connected**

On iOS 26 the correct connect flow is to create the Appium tunnel FIRST, then start CajunControl. Run this in a separate Terminal (needs sudo, keep it running):
```bash
sudo appium driver run xcuitest tunnel-creation -- --udid <UDID> --tunnel-registry-port 43000
# THEN start CajunControl:
cajuncontrol-start
```
CajunControl connects with `usePreinstalledWDA: true` (tells Appium to use the WDA already on the phone instead of rebuilding it) — the driver owns the WDA launch, never run `xcrun devicectl device process launch` by hand, it races the driver and crashes WDA. `cajunctl reconnect <udid>` creates just the Appium session (`com.facebook.WebDriverAgentRunner.xctrunner`).


**3. Phone not detected at all (doesn't appear in `cajunctl devices`)**
- Unplug and replug the USB cable
- Unlock the phone and tap "Trust" if prompted
- `xcrun xctrace list devices` to verify macOS sees it
- Restart CajunControl

### `cajunctl <cmd>` returns HTTP 503 "WDA not running"

WDA is installed but not currently active. Click the phone in the CajunControl sidebar to start a session, or run the reconnect flow directly:
```bash
cajunctl reconnect <udid>   # Appium session only (usePreinstalledWDA:true)
cajunctl install-wda        # if WDA was never installed
```

### `cajunctl install-wda` fails with "no Apple Development team ID"

```bash
CAJUN_TEAM_ID=JC8F4BYH2N cajunctl install-wda
```

Or add a Development certificate in Xcode (Settings → Accounts).

### Screenshots work but tap/type/swipe fail

WDA session may have staled. Re-select the device in the CajunControl sidebar to restart it.

### App not showing in Dock / wrong icon

```bash
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/CajunControl.app
killall Dock
```
If that doesn't work, log out and back in — macOS icon cache is aggressive.

### CajunControl not running

```bash
open /Applications/CajunControl.app
cajunctl status   # should return JSON
```
