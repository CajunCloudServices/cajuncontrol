#!/bin/bash
# CajunControl smoke tests — validates the HTTP API + cajunctl CLI.
# Prints PASS/FAIL per test and exits non-zero if any test fails.
#
# Usage:
#   ./tests/smoke_test.sh            # targets first booted simulator (else first real device)
#   CAJUN_DEVICE=<udid> ./tests/smoke_test.sh
set -uo pipefail

BASE="http://localhost:7070"
TMPDIR_C="${TMPDIR:-/tmp}/cajun_smoke"
mkdir -p "$TMPDIR_C"

PASS=0
FAIL=0

pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

# expect_ok <name> <url> <json-body> — POST and require HTTP 200 + {"success":true}
expect_ok() {
    local name="$1" url="$2" data="$3" out="$TMPDIR_C/last.json" code
    code=$(curl -s -o "$out" -w '%{http_code}' -X POST "$url" -H 'Content-Type: application/json' -d "$data")
    if [ "$code" = "200" ] && python3 -c "import json; assert json.load(open('$out')).get('success') is True" 2>/dev/null; then
        pass "$name → HTTP $code"
    else
        fail "$name → HTTP $code: $(tr -d '\n' < "$out")"
    fi
}

# --- Resolve target device: CAJUN_DEVICE, else first booted simulator, else first real device ---
DEVINFO=$(curl -s "$BASE/devices")
if [ -n "${CAJUN_DEVICE:-}" ]; then
    DEVICE="$CAJUN_DEVICE"
else
    DEVICE=$(printf '%s' "$DEVINFO" | python3 -c "import json,sys; devs=json.load(sys.stdin); sim=next((d['udid'] for d in devs if d['state']=='Booted' and d.get('isSimulator',True)),None); real=next((d['udid'] for d in devs if not d.get('isSimulator',True)),None); print(sim or real or '')" 2>/dev/null)
fi
if [ -z "$DEVICE" ]; then
    echo "FAIL: no booted device — boot a simulator or set CAJUN_DEVICE=<udid>"
    exit 1
fi
IS_SIM=$(printf '%s' "$DEVINFO" | python3 -c "import json,sys; devs=json.load(sys.stdin); print(str(next((d.get('isSimulator', True) for d in devs if d['udid']=='$DEVICE'), True)).lower())" 2>/dev/null)
echo "== Smoke test on device: $DEVICE (isSimulator=$IS_SIM)"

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
CAJUNCTL_HELP=$("$CAJUNCTL" 2>&1 || true)   # cajunctl exits 1 on no args; don't fail pipefail
if printf '%s' "$CAJUNCTL_HELP" | grep -q "install"; then
    pass "cajunctl usage lists install"
else
    fail "cajunctl usage does not list install"
fi
if printf '%s' "$CAJUNCTL_HELP" | grep -q "uninstall"; then
    pass "cajunctl usage lists uninstall"
else
    fail "cajunctl usage does not list uninstall"
fi

# --- Test 15b: cajunctl usage lists new commands (alert, press_key, orientation, privacy, keyboard, sleep) ---
for cmd in "alert" "press_key" "orientation" "privacy" "keyboard" "sleep"; do
    if printf '%s' "$CAJUNCTL_HELP" | grep -q "$cmd"; then
        pass "cajunctl usage lists $cmd"
    else
        fail "cajunctl usage does not list $cmd"
    fi
done

# --- Test 15c: cajunctl screenshot echoes the requested output path -------------------------------
CUSTOM_SHOT="$TMPDIR_C/custom_screenshot.png"
out=$(CAJUN_DEVICE="$DEVICE" "$CAJUNCTL" screenshot "$CUSTOM_SHOT" 2>&1)
if [ "$out" = "$CUSTOM_SHOT" ] && [ -s "$CUSTOM_SHOT" ]; then
    pass "cajunctl screenshot echoes custom path ($out)"
else
    fail "cajunctl screenshot echoed '$out' (expected '$CUSTOM_SHOT')"
fi

# --- Test 15d: cajunctl install auto-discovers newest iphoneos .app in DerivedData ----------------
FAKE_DD="$TMPDIR_C/DerivedData/FakeProj/Build/Products/Debug-iphoneos/FakeApp.app"
mkdir -p "$FAKE_DD"
touch "$FAKE_DD/FakeApp"
DISCOVERED=$(CAJUN_DERIVED_DATA="$TMPDIR_C/DerivedData" CAJUN_DEVICE="$DEVICE" "$CAJUNCTL" install 2>&1 >/dev/null || true)
if printf '%s' "$DISCOVERED" | grep -q "$FAKE_DD"; then
    pass "cajunctl install auto-discovers newest iphoneos .app ($DISCOVERED)"
else
    fail "cajunctl install auto-discovery → stderr: $DISCOVERED"
fi

# --- Test 15e: cajunctl install with empty DerivedData errors cleanly (no app found) ----------------
EMPTY_DD="$TMPDIR_C/DerivedDataEmpty"
mkdir -p "$EMPTY_DD"
NOTFOUND=$(CAJUN_DERIVED_DATA="$EMPTY_DD" CAJUN_DEVICE="$DEVICE" "$CAJUNCTL" install 2>&1 >/dev/null || true)
if printf '%s' "$NOTFOUND" | grep -q "no app path given and no iphoneos .app found"; then
    pass "cajunctl install with empty DerivedData reports no app found"
else
    fail "cajunctl install with empty DerivedData → stderr: $NOTFOUND"
fi

# --- Test 16: version endpoint ---------------------------------------------------
code=$(curl -s -o "$TMPDIR_C/version.json" -w '%{http_code}' "$BASE/version")
if [ "$code" = "200" ] && python3 -c "import json; d=json.load(open('$TMPDIR_C/version.json')); assert d.get('version') and d.get('api')" 2>/dev/null; then
    pass "version endpoint (GET /version → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/version.json"))"
else
    fail "version endpoint (GET /version → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/version.json"))"
fi

# --- Test 17: apps list returns array of {bundleId,name} --------------------------
code=$(curl -s -o "$TMPDIR_C/apps.json" -w '%{http_code}' "$BASE/devices/$DEVICE/apps")
if [ "$code" = "200" ] && python3 -c "
import json
apps = json.load(open('$TMPDIR_C/apps.json'))
assert isinstance(apps, list)
for a in apps:
    assert isinstance(a, dict) and 'bundleId' in a and 'name' in a
" 2>/dev/null; then
    n=$(python3 -c "import json; print(len(json.load(open('$TMPDIR_C/apps.json'))))" 2>/dev/null)
    pass "apps list → array of {bundleId,name} (HTTP $code, $n apps)"
elif [ "$code" = "501" ] && [ "$IS_SIM" = "false" ]; then
    pass "apps list → HTTP 501 (real-device app listing unsupported, documented)"
else
    fail "apps list → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/apps.json")"
fi

# --- Test 18: app launch (Settings) -------------------------------------------------
BUNDLE="com.apple.Preferences"
expect_ok "app launch ($BUNDLE)" "$BASE/devices/$DEVICE/app/launch" "{\"bundle_id\":\"$BUNDLE\"}"

# --- Test 19: assert_exists positive (Settings is visible) ---------------------------
code=$(curl -s -o "$TMPDIR_C/assert_exists.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/assert_exists" \
    -H 'Content-Type: application/json' -d '{"text":"Settings","timeout_ms":8000}')
if [ "$code" = "200" ] && python3 -c "import json; d=json.load(open('$TMPDIR_C/assert_exists.json')); assert d.get('success') is True and 'x' in d and 'y' in d" 2>/dev/null; then
    pass "assert_exists found \"Settings\" (HTTP $code)"
else
    fail "assert_exists \"Settings\" → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/assert_exists.json")"
fi

# --- Test 20: assert_not_exists with absent text → 200 ------------------------------
TEXT_ABSENT="__SMOKE_ABSENT_$(date +%s)__"
code=$(curl -s -o "$TMPDIR_C/assert_not_exists.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/assert_not_exists" \
    -H 'Content-Type: application/json' -d "{\"text\":\"$TEXT_ABSENT\",\"timeout_ms\":200}")
if [ "$code" = "200" ] && python3 -c "import json; assert json.load(open('$TMPDIR_C/assert_not_exists.json')).get('success') is True" 2>/dev/null; then
    pass "assert_not_exists absent text → HTTP $code"
else
    fail "assert_not_exists absent text → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/assert_not_exists.json")"
fi

# --- Test 21: ocr returns array of recognized elements ------------------------------
code=$(curl -s -o "$TMPDIR_C/ocr.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/ocr" \
    -H 'Content-Type: application/json' -d '{}')
if [ "$code" = "200" ] && python3 -c "
import json
els = json.load(open('$TMPDIR_C/ocr.json'))
assert isinstance(els, list)
for e in els:
    for k in ('text','x','y','width','height','confidence'): assert k in e
" 2>/dev/null; then
    n=$(python3 -c "import json; print(len(json.load(open('$TMPDIR_C/ocr.json'))))" 2>/dev/null)
    pass "ocr → array of elements (HTTP $code, $n elements)"
else
    fail "ocr → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/ocr.json")"
fi

# --- Test 22: find_text endpoint returns valid JSON (OCR may or may not find text) ----
code=$(curl -s -o "$TMPDIR_C/find.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/find_text" \
    -H 'Content-Type: application/json' -d '{"text":"Settings"}')
if [ "$code" = "200" ] && python3 -c "import json; d=json.load(open('$TMPDIR_C/find.json')); assert 'found' in d" 2>/dev/null; then
    pass "find_text endpoint returns valid JSON (HTTP $code: $(tr -d '\n' < "$TMPDIR_C/find.json"))"
else
    fail "find_text → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/find.json")"
fi

# --- Test 23: tap_text with absent text returns 404 ----------------------------------
TEXT_ABSENT="__SMOKE_TAPTEXT_$(date +%s)__"
code=$(curl -s -o "$TMPDIR_C/tap_text.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/tap_text" \
    -H 'Content-Type: application/json' -d "{\"text\":\"$TEXT_ABSENT\"}")
if [ "$code" = "404" ]; then
    pass "tap_text absent text → HTTP 404 (text not on screen)"
else
    fail "tap_text absent text expected HTTP 404, got $code: $(tr -d '\n' < "$TMPDIR_C/tap_text.json")"
fi

# --- Test 24: app kill (Settings) ------------------------------------------------------
expect_ok "app kill ($BUNDLE)" "$BASE/devices/$DEVICE/app/kill" "{\"bundle_id\":\"$BUNDLE\"}"

# --- Test 25: long_press ----------------------------------------------------------------
expect_ok "long_press at ($X,$Y)" "$BASE/devices/$DEVICE/long_press" "{\"x\":$X,\"y\":$Y,\"duration_ms\":500}"

# --- Test 26: double_tap -----------------------------------------------------------------
expect_ok "double_tap at ($X,$Y)" "$BASE/devices/$DEVICE/double_tap" "{\"x\":$X,\"y\":$Y}"

# --- Test 27: swipe ------------------------------------------------------------------------
expect_ok "swipe ($X,$Y → $X,$((H/3)))" "$BASE/devices/$DEVICE/swipe" "{\"from_x\":$X,\"from_y\":$Y,\"to_x\":$X,\"to_y\":$((H/3))}"

# --- Test 28: type — focus Settings search field, then type --------------------------------
curl -s -o /dev/null -X POST "$BASE/devices/$DEVICE/app/launch" \
    -H 'Content-Type: application/json' -d "{\"bundle_id\":\"$BUNDLE\"}"
curl -s -o /dev/null -X POST "$BASE/devices/$DEVICE/wait_stable" \
    -H 'Content-Type: application/json' -d '{"timeout_ms":1500}'
code=$(curl -s -o "$TMPDIR_C/type_focus.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/tap_text" \
    -H 'Content-Type: application/json' -d '{"text":"Search"}')
if [ "$code" != "200" ]; then
    fail "type: focus search field (tap_text \"Search\") → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/type_focus.json")"
else
    code=$(curl -s -o "$TMPDIR_C/type.json" -w '%{http_code}' -X POST "$BASE/devices/$DEVICE/type" \
        -H 'Content-Type: application/json' -d '{"text":"smoke"}')
    if [ "$code" = "200" ] && python3 -c "import json; assert json.load(open('$TMPDIR_C/type.json')).get('success') is True" 2>/dev/null; then
        pass "type \"smoke\" into focused field → HTTP $code"
    else
        fail "type → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/type.json")"
    fi
fi

# --- Test 29: open_url (simulator only; simctl openurl) -----------------------------------
if [ "$IS_SIM" = "false" ]; then
    pass "open_url → skipped (simctl openurl unsupported on real device)"
else
    expect_ok "open_url (https://example.com)" "$BASE/devices/$DEVICE/open_url" '{"url":"https://example.com"}'
fi

# --- Test 30: pasteboard get ----------------------------------------------------------------
code=$(curl -s -o "$TMPDIR_C/pasteboard.json" -w '%{http_code}' "$BASE/devices/$DEVICE/pasteboard")
if [ "$code" = "200" ] && python3 -c "import json; d=json.load(open('$TMPDIR_C/pasteboard.json')); assert isinstance(d.get('text'), str)" 2>/dev/null; then
    pass "pasteboard get → {\"text\":\"...\"} (HTTP $code)"
else
    fail "pasteboard get → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/pasteboard.json")"
fi

# --- Test 31: shake --------------------------------------------------------------------------
expect_ok "shake" "$BASE/devices/$DEVICE/shake" '{}'

# --- Test 32: status_bar override + clear (simulator only) ------------------------------------
if [ "$IS_SIM" = "false" ]; then
    pass "status_bar → skipped (simctl status_bar unsupported on real device)"
else
    expect_ok "status_bar override (9:41)" "$BASE/devices/$DEVICE/status_bar" \
        '{"time":"9:41","battery_state":"charged","battery_level":100,"wifi_bars":3}'
    code=$(curl -s -o "$TMPDIR_C/status_bar_clear.json" -w '%{http_code}' -X DELETE "$BASE/devices/$DEVICE/status_bar")
    if [ "$code" = "200" ]; then
        pass "status_bar clear (DELETE) → HTTP $code"
    else
        fail "status_bar clear (DELETE) → HTTP $code: $(tr -d '\n' < "$TMPDIR_C/status_bar_clear.json")"
    fi
fi

# --- Test 33: alert dismiss (safe when no alert present) ---------------------------------------
expect_ok "alert dismiss" "$BASE/devices/$DEVICE/alert/dismiss" '{}'

# --- Test 34: press_key ---------------------------------------------------------------------------
expect_ok "press_key (home)" "$BASE/devices/$DEVICE/press_key" '{"key":"home"}'

# --- Summary --------------------------------------------------------------------
echo ""
echo "== Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
