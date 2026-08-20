#!/bin/bash
# CajunControl installer
# Usage: curl -fsSL https://raw.githubusercontent.com/CajunCloudServices/cajuncontrol/main/install.sh | bash
set -e

REPO="CajunCloudServices/cajuncontrol"
APP_NAME="CajunControl"
INSTALL_DIR="/Applications"

echo "Installing $APP_NAME..."

# ── 1. Xcode Command Line Tools ──────────────────────────────────────────────
if ! xcode-select -p &>/dev/null; then
    echo "Installing Xcode Command Line Tools..."
    xcode-select --install
    echo "After Xcode CLI tools finish installing, re-run this script."
    exit 0
fi

# ── 2. Download latest release ────────────────────────────────────────────────
echo "Fetching latest release from GitHub..."
RELEASE_URL=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | python3 -c "
import sys,json
data=json.load(sys.stdin)
assets=data.get('assets',[])
dmg=[a for a in assets if a['name'].endswith('.dmg')]
zip=[a for a in assets if a['name'].endswith('.zip')]
found=dmg or zip
if found: print(found[0]['browser_download_url'])
" 2>/dev/null)

if [ -n "$RELEASE_URL" ]; then
    # Pre-built release available — download it
    TMPFILE=$(mktemp /tmp/cajuncontrol-XXXXXX)
    echo "Downloading $APP_NAME..."
    curl -fsSL "$RELEASE_URL" -o "$TMPFILE"

    if [[ "$RELEASE_URL" == *.dmg ]]; then
        MOUNT=$(hdiutil attach -nobrowse -quiet "$TMPFILE" | grep Volumes | awk '{print $3}')
        cp -R "$MOUNT/$APP_NAME.app" "$INSTALL_DIR/"
        hdiutil detach "$MOUNT" -quiet
    else
        unzip -q "$TMPFILE" -d /tmp/cajuncontrol-unzip/
        cp -R "/tmp/cajuncontrol-unzip/$APP_NAME.app" "$INSTALL_DIR/"
        rm -rf /tmp/cajuncontrol-unzip/
    fi
    rm -f "$TMPFILE"
else
    # No pre-built release — build from source
    echo "No pre-built release found. Building from source..."
    if ! command -v git &>/dev/null; then
        echo "Error: git not found. Install Xcode or git first."
        exit 1
    fi
    TMPDIR=$(mktemp -d)
    git clone --depth 1 "https://github.com/$REPO.git" "$TMPDIR/cajuncontrol"
    cd "$TMPDIR/cajuncontrol"
    make install
    cd /
    rm -rf "$TMPDIR"
fi

# ── 3. Install CLI tools if building from source didn't do it ─────────────────
if ! command -v cajunctl &>/dev/null; then
    mkdir -p ~/bin
    # Try to grab cajunctl from the installed app bundle's Resources
    if [ -f "$INSTALL_DIR/$APP_NAME.app/Contents/Resources/cajunctl" ]; then
        cp "$INSTALL_DIR/$APP_NAME.app/Contents/Resources/cajunctl" ~/bin/cajunctl
        chmod +x ~/bin/cajunctl
    fi
fi

# ── 4. Open ───────────────────────────────────────────────────────────────────
echo ""
echo "✓ $APP_NAME installed to $INSTALL_DIR/$APP_NAME.app"
echo ""
echo "Launching — on first open, click 'Allow' in System Settings when prompted."
echo "That's the only setup step."
echo ""
open "$INSTALL_DIR/$APP_NAME.app"
