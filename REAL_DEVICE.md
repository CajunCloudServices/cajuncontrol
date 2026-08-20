# Real Device Support (iOS 17+)

CajunControl controls real iPhones via WebDriverAgent (WDA) over a RemoteXPC tunnel.
iOS 26 broke the old `iproxy`/USB-forward path entirely — this is the replacement.

## How it works

```
iPhone (USB)
  └── RemoteXPC tunnel  (sudo tunnel-creation, keeps running)
        └── xcodebuild test-without-building  (keeps WDA alive on device)
              └── WDA HTTP server at [fde1:xxx]:8100  (device's IPv6 via tunnel)
                    └── Appium session (webDriverAgentUrl=http://[IPv6]:8100)
                          └── CajunControl
```

Key insight: Appium's built-in port forwarding (`localhost:8100`) is broken on
iOS 26. The fix is to point Appium directly at WDA's IPv6 address using
`webDriverAgentUrl`. CajunControl reads that address from the tunnel registry at
startup via `http://localhost:43000/remotexpc/tunnels/<udid>`.

## Setup

### Prerequisites

- **Xcode** — install from the Mac App Store (needed for signing + build tools)
- **Node.js** — `brew install node` (everything else installs automatically)

### Install CajunControl

```bash
# Clone the repo and build
git clone <repo-url> cajuncontrol && cd cajuncontrol
make install
```

### First launch

```bash
open /Applications/CajunControl.app
```

On first launch:
1. **System Settings opens automatically** → General → Login Items. Toggle the
   CajunControl helper to allow it. This is the only manual step, ever.
2. Appium and the xcuitest driver install silently in the background.
3. Plug in your iPhone and click it in the device list.
4. CajunControl builds and installs WebDriverAgent on the phone automatically
   (~2 minutes, first time only). Your phone may show a white screen briefly.
5. The live feed appears. Done.

Every launch after that: open the app, click your phone, it connects.

## What the app automates

| Step | How |
|------|-----|
| RemoteXPC tunnel (root) | Privileged helper daemon (SMAppService) |
| Appium install | `npm install -g appium` on first launch |
| xcuitest driver install | `appium driver install xcuitest@12.5.0` on first launch |
| WDA build + install | `xcodebuild` + `devicectl` when first connecting a phone |
| WDA process management | `xcodebuild test-without-building` kept alive per device |
| Config file | Written by `cajunctl install-wda` or auto-install |

The only thing CajunControl can't do automatically is the System Settings toggle
(macOS requires explicit user consent for privileged daemons).

## Why xcodebuild must keep running

WDA is an XCTest bundle. `devicectl device process launch` only starts the host
shell — the HTTP server never starts. `xcodebuild test-without-building` invokes
the XCTest runtime which actually runs WDA's HTTP server. WDA stays alive as long
as xcodebuild is running.

CajunControl tracks the xcodebuild process per-device in a static dictionary and
never starts a second one for the same device, so WDA is only installed once per
session (the first `test-without-building` run does an install; subsequent ones
see it's already running and skip it).

## Troubleshooting

**"RemoteXPC tunnel not running"** — the sudo tunnel-creation terminal closed.
Re-run it and click the device again.

**WDA gets reinstalled every click** — `xcodeTeamId` is missing from
`~/.cajuncontrol/config.json`. Add it and restart CajunControl.

**Phone not listed in CajunControl** — device is locked or "Trust This Computer"
wasn't tapped. Unlock the phone, accept the trust dialog, replug.

**"tunnelState: unavailable"** — remoted/usbmuxd crashed. Run:
```bash
sudo killall -9 remoted remotepairingd CoreDeviceService usbmuxd
```
Then replug the phone and re-run the tunnel-creation command.

**Screenshots freeze / session drops** — xcodebuild exited (sometimes happens
after ~2hrs). Run `cajuncontrol-start` again to restart everything.

## Bundle ID note

WDA is installed as `com.facebook.WebDriverAgentRunner.xctrunner`. Appium's
xcuitest driver automatically appends `.xctrunner` to whatever you pass as
`updatedWDABundleId`, so CajunControl passes `com.facebook.WebDriverAgentRunner`
(no suffix). Passing the full bundle ID causes a doubled `xctrunner.xctrunner`
error.
