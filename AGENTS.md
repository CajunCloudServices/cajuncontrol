# CajunControl — iOS Device Automation CLI

cajunctl is a standalone CLI for controlling iOS devices. No GUI, no app.

## Setup

```bash
# Install everything
curl -fsSL https://get.cajuncloudservices.com/cajuncontrol/install-macos.sh | bash

# First time with real iPhone (builds + installs WDA once)
cajunctl install-wda
```

## Usage

```bash
CAJUN_DEVICE=<udid> cajunctl <command>
# Default: first real device, then first booted simulator
```

## Commands

```
screenshot [file]     Take screenshot
ocr                   OCR current screen → JSON [{text,x,y,width,height}]
ui_tree               Accessibility tree XML
tap x y               Tap at coordinates
tap_element text      Find element by text and tap
tap_text text         OCR-based tap
swipe fx fy tx ty [ms]
scroll up|down|left|right
long_press x y [ms]
double_tap x y
type text             Type text into focused field
home                  Press home button
press_key home|volumeup|volumedown|power
launch bundle_id      Launch app
kill bundle_id        Kill app
assert_exists text [ms]   Wait for element
assert_gone text [ms]
scroll_to text [direction]
find text             Find element coords
battery               Battery level + state
screen_size           Screen dimensions
install [app.app]     Install .app
devices               List all devices
reconnect             Create fresh session
install-wda           Build + install WebDriverAgent (real devices, once)
```

## Session management

Sessions persist in `~/.cajuncontrol/session_<udid>.json` and reuse automatically.
Appium starts automatically on port 4723 if not running.
