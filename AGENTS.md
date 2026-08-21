# cajunctl — iOS Device Control CLI

**No GUI. No app. Pure CLI.** Controls real iPhones and iOS simulators via Appium.

## Install

```bash
curl -fsSL https://get.cajuncloudservices.com/cajuncontrol/install-macos.sh | bash
```

## First-time real device setup

```bash
cajunctl install-wda   # builds + installs WDA on the device (~3 min, once per device)
```

## Quick start

```bash
cajunctl guide          # full command reference
cajunctl devices        # list all devices with UDIDs
cajunctl screenshot     # take a screenshot → /tmp/cajun_screenshot.png
cajunctl ocr            # OCR current screen → JSON [{text,x,y,width,height}]
```

Target a specific device:
```bash
export CAJUN_DEVICE=00008130-000C58820232001C
cajunctl screenshot /tmp/screen.png
```

## All commands

```
screenshot [file]           Take screenshot (PNG)
ocr                         OCR screen → JSON array
ui_tree                     Accessibility tree XML
tap x y                     Tap at coordinates
tap_element "text"          Find by label and tap
tap_text "text"             OCR-based tap
swipe fx fy tx ty [ms]      Swipe gesture
scroll up|down|left|right   Scroll
long_press x y [ms]         Long press
double_tap x y              Double tap
type "text"                 Type text
home                        Home button
press_key home|volumeup|volumedown|power
launch com.example.App      Launch app by bundle ID
kill com.example.App        Kill app
install [/path/to.app]      Install app (no path = newest DerivedData build)
uninstall com.example.App   Uninstall app
assert_exists "text" [ms]   Wait for text on screen (default 5000ms)
assert_gone "text" [ms]     Wait for text to disappear
find "text"                 Return {x,y} of element
scroll_to "text" [dir]      Scroll until text visible
battery                     {"level":0.85,"state":2}
screen_size                 {"width":402,"height":874}
device                      Current device UDID + type
devices                     All simulators + real devices
reconnect                   Force new session
install-wda                 Build + install WebDriverAgent
guide                       This reference
```

## Troubleshooting

### WDA uninstalled / automation stopped
```bash
cajunctl install-wda          # reinstalls WDA on device (~2 min)
cajunctl screenshot           # verify — takes 60-90s first connect
```

### "Failed to create session" or port conflict
```bash
cajunctl reconnect            # auto-clears port 8100, creates fresh session
```
If reconnect still fails, check the actual error — cajunctl prints it now.

### Real device first connect is slow (60-90s)
Normal. xcodebuild boots WDA. Don't give up — wait for it.


### Device in unavailable state (xcodebuild exits 65 / session never creates)
cajunctl will detect this and print the fix. You cannot run it — tell the user:
```
The device needs a daemon restart. Ask user to run:
sudo killall -9 remoted remotepairingd CoreDeviceService usbmuxd
Then unplug and replug the phone.
Then: cajunctl install-wda && cajunctl screenshot
```
Signs: repeated "xcodebuild exited with code 65", device shows "available (paired)" not "connected".

### Complete reset from scratch
```bash
cajunctl install-wda          # rebuild + reinstall WDA
cajunctl screenshot           # confirm live (~60-90s)
```

## Session persistence

Sessions are cached in `~/.cajuncontrol/session_<udid>.json` and reused across invocations.
Appium starts automatically on port 4723.

## Verified working on

- iOS 26.6 real device (iPhone 15 Pro)
- iOS simulators (iPhone 17 Pro)
- macOS 26 Tahoe
