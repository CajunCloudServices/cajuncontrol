#!/bin/bash
# CajunControl smoke tests — validates the HTTP API + cajunctl CLI.
# Prints PASS/FAIL per test and exits non-zero if any test fails.
#
# Usage:
#   ./tests/smoke_test.sh            # targets first booted device
#   CAJUN_DEVICE=<udid> ./tests/smoke_test.sh
set -uo pipefail

BASE="http://localhost:7070"
TMPDIR_C="${TMPDIR:-/tmp}/cajun_smoke"
mkdir -p "$TMPDIR_C"

PASS=0
FAIL=0

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# --- Resolve target device: CAJUN_DEVICE or first booted ---------------------
if [ -n "${CAJUN_DEVICE:-}" ]; then
    DEVICE="$CAJUN_DEVICE"
else
    DEVICE=$(curl -s "$BASE/devices" | python3 -c "import json,sys; devs=json.load(sys.stdin); print(next((d['udid'] for d in devs if d['state']=='Booted'), ''))" 2>/dev/null)
fi
if [ -z "$DEVICE" ]; then
    echo "FAIL: no booted device — boot a simulator or set CAJUN_DEVICE=<udid>"
    exit 1
fi
echo "== Smoke test on device: $DEVICE"

# --- Test 1: CajunControl is running ----------------------------------------
code=$(curl -s -o "$TMPDIR_C/status.json" -w '%{http_code}' "$BASE/status")
if [ "$code" = "200" ] && python3 -c "import json; json.load(open('$TMPDIR_C/status.json'))" 2>/dev/null; then
    pass "CajunControl running (GET /status → HTTP $code)"
else
    fail "CajunControl not reachable (GET /status → HTTP $code)"
fi

# --- Test 2: at least one booted device --------------------------------------
code=$(curl -s -o "$TMPDIR_C/devices.json" -w '%{http_code}' "$BASE/devices")
if [ "$code" = "200" ] && python3 -c "import json,sys; d=json.load(open('$TMPDIR_C/devices.json')); assert any(x.get('state')=='Booted' for x in d)" 2>/dev/null; then
    pass "devices list has ≥1 booted device"
else
    fail "no booted device in /devices"
fi

# --- Test 3: screenshot is a PNG ----------------------------------------------
code=$(curl -s -o "$TMPDIR_C/shot.png" -w '%{http_code}' "$BASE/devices/$DEVICE/screenshot")
if [ "$code" = "200" ] && python3 -c "d=open('$TMPDIR_C/shot.png','rb').read(8); assert d==b'\x89PNG\r\n\x1a\n'" 2>/dev/null; then
    pass "screenshot is a valid PNG ($(wc -c < "$TMPDIR_C/shot.png") bytes)"
else
    fail "screenshot not a PNG (HTTP $code)"
fi

# --- Test 4: screen_size returns valid dimensions -------------------------------
code=$(curl -s -o "$TMPDIR_C/screen_size.json" -w '%{http_code}' "$BASE/devices/$DEVICE/screen_size")
sz=$(cat "$TMPDIR_C/screen_size.json" 2>/dev/null)
W=$(python3 -c "import json,sys; d=json.loads(sys.argv[1]); print(int(d.get('width',0)))" "$sz" 2>/dev/null)
H=$(python3 -c "import json,sys; d=json.loads(sys.argv[1]); print(int(d.get('height',0)))" "$sz" 2>/dev/null)
if [ "$code" = "200" ] && [ -n "$W" ] && [ "$W" -gt 0 ] && [ -n "$H" ] && [ "$H" -gt 0 ]; then
    pass "screen_size returned dimensions ${W}x${H} (HTTP $code)"
else
    fail "screen_size did not return valid dimensions (HTTP $code: $sz)"
    W=390; H=844
fi
X=$((W / 2)); Y=$((H / 2))

# --- Test 5: tap at center of screen ------------------------------------------
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/tap" \
    -H 'Content-Type: application/json' -d "{\"x\":$X,\"y\":$Y}")
if [ "$code" = "200" ]; then
    pass "tap at center ($X,$Y) → HTTP $code"
else
    fail "tap at center failed → HTTP $code"
fi

# --- Test 6: home button -------------------------------------------------------
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/home" \
    -H 'Content-Type: application/json' -d '{}')
if [ "$code" = "200" ]; then
    pass "home button → HTTP $code"
else
    fail "home button failed → HTTP $code"
fi

# --- Test 7: scroll direction ----------------------------------------------------
code=$(curl -s -o "$TMPDIR_C/scroll.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/scroll" \
    -H 'Content-Type: application/json' -d '{"direction":"down"}')
if [ "$code" = "200" ] && python3 -c "import json; d=json.load(open('$TMPDIR_C/scroll.json')); assert d.get('success') is True" 2>/dev/null; then
    pass "scroll direction (down) → HTTP $code"
else
    fail "scroll direction failed → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/scroll.json")"
fi

# --- Test 8: assert_gone — element that definitely does not exist returns 404 ----
TEXT="__SMOKE_NONEXISTENT_$(date +%s)__"
code=$(curl -s -o "$TMPDIR_C/assert.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/assert_exists" \
    -H 'Content-Type: application/json' -d "{\"text\":\"$TEXT\",\"timeout_ms\":100}")
if [ "$code" = "404" ]; then
    pass "assert_gone: nonexistent element returns HTTP 404 (server still alive)"
else
    fail "assert_gone: expected HTTP 404 for nonexistent element, got $code"
fi

# --- Test 9: battery endpoint returns JSON with level ------------------------------
code=$(curl -s -o "$TMPDIR_C/battery.json" -w '%{http_code}' "$BASE/devices/$DEVICE/battery")
if [ "$code" = "200" ] && python3 -c "import json; d=json.load(open('$TMPDIR_C/battery.json')); assert 'level' in d" 2>/dev/null; then
    pass "battery endpoint returned JSON with level (HTTP $code: $(tr -d '\n' < "$TMPDIR_C/battery.json"))"
else
    fail "battery endpoint did not return JSON with level (HTTP $code)"
fi

# --- Test 10: wait_stable ---------------------------------------------------------
code=$(curl -s -o "$TMPDIR_C/stable.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/wait_stable" \
    -H 'Content-Type: application/json' -d '{"timeout_ms":2000}')
if [ "$code" = "200" ] && python3 -c "import json; json.load(open('$TMPDIR_C/stable.json'))" 2>/dev/null; then
    pass "wait_stable → HTTP $code"
else
    fail "wait_stable failed → HTTP $code"
fi

# --- Test 11: cajunctl works ------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CAJUNCTL="$SCRIPT_DIR/../cajunctl"
if [ ! -x "$CAJUNCTL" ]; then
    fail "cajunctl not executable"
elif out=$(CAJUN_DEVICE="$DEVICE" "$CAJUNCTL" status 2>&1) && [ -n "$out" ]; then
    pass "cajunctl status returned output"
else
    fail "cajunctl failed: $out"
fi

# --- Test 12: app/install rejects missing path (400) --------------------------------
code=$(curl -s -o "$TMPDIR_C/install.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/app/install" \
    -H 'Content-Type: application/json' -d '{}')
if [ "$code" = "400" ]; then
    pass "app/install with no path → HTTP 400"
else
    fail "app/install with no path expected HTTP 400, got $code"
fi

# --- Test 13: app/uninstall rejects missing bundleId (400) -----------------------------
code=$(curl -s -o "$TMPDIR_C/uninstall.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/app/uninstall" \
    -H 'Content-Type: application/json' -d '{}')
if [ "$code" = "400" ]; then
    pass "app/uninstall with no bundleId → HTTP 400"
else
    fail "app/uninstall with no bundleId expected HTTP 400, got $code"
fi

# --- Test 14: record/stop with no active recording returns 404 ---------------------------
code=$(curl -s -o "$TMPDIR_C/recordstop.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/record/stop" \
    -H 'Content-Type: application/json' -d '{}')
if [ "$code" = "404" ]; then
    pass "record/stop with no active recording → HTTP 404"
else
    fail "record/stop with no active recording expected HTTP 404, got $code"
fi

# --- Test 15: cajunctl exposes install/uninstall subcommands -------------------------------
if "$CAJUNCTL" 2>&1 | grep -q "install"; then
    pass "cajunctl usage lists install"
else
    fail "cajunctl usage does not list install"
fi
if "$CAJUNCTL" 2>&1 | grep -q "uninstall"; then
    pass "cajunctl usage lists uninstall"
else
    fail "cajunctl usage does not list uninstall"
fi

# --- Summary --------------------------------------------------------------------
echo ""
echo "== Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
