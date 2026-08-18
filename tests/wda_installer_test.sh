#!/bin/bash
# Behavioral tests for the WDAInstaller progress classifier — validates that
# real xcodebuild output lines map to the "Compiling… / Signing… / Installing…"
# steps the app shows during an in-app WDA install. Compiles the Swift sources
# on the fly so the pure classification logic is exercised end-to-end.
# Requires macOS with a Swift toolchain (swiftc); skips cleanly otherwise.
#
# Usage: ./tests/wda_installer_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
TMP="${TMPDIR:-/tmp}/cajun_wda_classifier"
mkdir -p "$TMP"

if ! command -v swiftc >/dev/null 2>&1; then
    echo "SKIP: swiftc not found — run on macOS with Xcode installed (wda_installer_test.sh)"
    exit 0
fi

swiftc -swift-version 6 \
    "$ROOT/Sources/Core/WDAInstaller.swift" \
    "$ROOT/Sources/Core/CajunControlConfig.swift" \
    "$HERE/wda_installer_src/main.swift" \
    -o "$TMP/wda_installer_test" || {
    echo "FAIL: WDAInstaller.swift did not compile"
    exit 1
}

"$TMP/wda_installer_test"
