# CajunControl — Device Automation for AI Agents

Control iOS simulators and your real iPhone from any Claude Code agent on this Mac.
No MobAI subscription needed. Already running at `localhost:7070`.

## One-liner to get a screenshot

```bash
cajunctl screenshot   # saves to /tmp/cajun_screenshot.png, prints path
```

## Most useful commands

```bash
cajunctl devices                     # list all devices (real phone first)
cajunctl screenshot                  # screenshot → /tmp/cajun_screenshot.png
cajunctl tap 340 434                 # tap at logical coordinates
cajunctl tap_element "Settings"      # find element by label and tap it
cajunctl tap_text "Login"            # OCR-based tap (works in React Native / Flutter)
cajunctl type "hello world"          # type text into focused field
cajunctl scroll_to "Privacy"         # scroll until element is visible
cajunctl assert_exists "Home" 5000   # wait up to 5s for element, exit 0 = found
cajunctl assert_gone "Loading" 3000  # wait up to 3s for element to disappear
cajunctl wait_stable                 # wait until screen stops changing
cajunctl home                        # press home button
cajunctl ui_tree                     # print full accessibility tree XML
cajunctl ocr                         # print all visible text with x/y coords
cajunctl find "Submit"               # find element, print coords as JSON
cajunctl launch com.apple.Preferences  # launch app by bundle ID
cajunctl kill   com.apple.Preferences  # kill app
cajunctl open_url "myapp://screen"   # open URL or deep link
cajunctl status                      # API health check
```

## Reading the screen (most important for agents)

```bash
# Take screenshot, read it visually
cajunctl screenshot && cat /tmp/cajun_screenshot.png   # binary, view it

# Find text on screen without tapping
cajunctl find "Continue"
# → {"found":true,"x":196,"y":600,"width":120,"height":44}

# Get all visible text + coordinates
cajunctl ocr
# → Welcome 50 120
# → Sign in 180 300
# → Continue 196 600
```

## Full flow example (what a typical agent does)

```bash
# 1. Launch the app
cajunctl launch com.example.myapp

# 2. Wait for it to load
cajunctl assert_exists "Welcome" 10000

# 3. Interact
cajunctl tap_element "Sign In"
cajunctl type "user@example.com"
cajunctl tap_element "Continue"

# 4. Verify
cajunctl assert_exists "Home" 5000 && echo "Login succeeded"

# 5. Take a screenshot to verify visually
cajunctl screenshot
```

## Targeting a specific device

```bash
# Default = first booted simulator
cajunctl status

# Use your real iPhone
CAJUN_DEVICE=00008130-000C58820232001C cajunctl screenshot

# Or set permanently in your session
export CAJUN_DEVICE=00008130-000C58820232001C
cajunctl screenshot
```

## Current booted devices

- **Simulator**: `336627A3-C449-44C8-BC0D-7919BEA312C2` — iPhone 17 Pro (iOS 26.5)
- **Real phone**: `00008130-000C58820232001C` — Lajic Pajam iPhone 15 Pro (iOS 26.6)

## Coordinates

- Simulator: **402 × 874** logical points (3× retina = 1206 × 2622 pixels)
- Real phone: **393 × 852** logical points
- Use `cajunctl screen_size` to get the current device's dimensions

## Prerequisites (already set up)

- CajunControl.app is running (auto-starts Appium)
- Simulator is booted
- For real phone: WDA is installed via Xcode (one-time setup already done)

## HTTP API directly (if you need more control)

All commands are just `curl` calls to `localhost:7070`:

```bash
curl -s http://localhost:7070/devices/336627A3.../tap \
  -X POST -H 'Content-Type: application/json' \
  -d '{"x": 340, "y": 434}'
```

Full API: 45+ endpoints. See `README.md` for complete reference.
