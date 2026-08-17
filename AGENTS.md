# CajunControl — iOS Device Control API

HTTP API on `http://localhost:7070`. Controls iOS simulators and real iPhones.
CLI: `cajunctl <command>` (on PATH on this Mac).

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

Default target = first booted simulator. Override:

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
`assert_exists text [ms]` `assert_gone text [ms]` `wait_stable` `scroll_to text`  
`ocr` `find text` `ui_tree` `screen_size` `battery` `location lat lon`  
`pasteboard [text]` `status_bar` `push bundle [msg]` `shake` `privacy action service bundle_id`  
`keyboard key` `keyboard/dismiss` `sleep <ms>` `alert accept|deny|dismiss` `devices` `status` `version`
