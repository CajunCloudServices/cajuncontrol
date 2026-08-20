#!/bin/bash
# Behavioral tests for the WDAErrorMessage formatter — validates that real
# failure messages map to clear, self-contained in-app messages with a reason
# and a next step, and that no output ever points the user at a terminal
# command ("cajunctl", "Terminal", "appium --port", "xcode-select").
#
# Compiles the REAL Sources/Core/WDAErrorMessage.swift with a Foundation-only
# test main (tests/wda_error_message_src/main.swift) so it exercises production
# code, not a copy. Requires swiftc (run on the Mac); skips cleanly otherwise.
#
# Usage: ./tests/wda_error_message_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$HERE/.."
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cajun_wda_error_message_test.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

if ! command -v swiftc >/dev/null 2>&1; then
    echo "SKIP: swiftc not found — run on macOS with Xcode installed (wda_error_message_test.sh)"
    exit 0
fi

swiftc -swift-version 6 \
    "$ROOT/Sources/Core/WDAErrorMessage.swift" \
    "$HERE/wda_error_message_src/main.swift" \
    -o "$TMP/runner" 2>"$TMP/build.err" || {
    echo "FAIL: WDAErrorMessage.swift did not compile"
    cat "$TMP/build.err"
    exit 1
}

out=$("$TMP/runner" 2>&1)
rc=$?
echo "$out"

echo ""
PASS=$(printf '%s\n' "$out" | grep -c '^PASS:')
FAIL=$(printf '%s\n' "$out" | grep -c '^FAIL:')
echo "== WDAErrorMessage formatter: $PASS passed, $FAIL failed (exit=$rc)"
[ "$FAIL" -eq 0 ] && [ "$rc" -eq 0 ]
