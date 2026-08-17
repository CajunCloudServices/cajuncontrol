#!/bin/bash
# install-wda CLI flow tests — validates cajunctl's one-time WDA provisioning.
# Runs standalone with NO Mac/Xcode/simulator required: a fake HTTP API on
# :7070 serves /status + /devices, and PATH is shadowed with mock xcodebuild /
# xcrun / git / security binaries that record their invocations so the flow's
# command sequence can be asserted behaviorally.
#
# Usage: ./tests/install_wda_test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CAJUNCTL="$SCRIPT_DIR/../cajunctl"

PASS=0
FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cajun_wda_test.XXXXXX")"
SERVER_PID=""
cleanup() { [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null; rm -rf "$TMP"; }
trap cleanup EXIT

# --- Fake HTTP API on :7070 -----------------------------------------------------
DEVICES_FILE="$TMP/devices.json"
cat > "$TMP/fake_server.py" <<'PY'
import http.server, json, os
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == '/status':
            self.send_response(200); self.send_header('Content-Type','application/json'); self.end_headers()
            self.wfile.write(b'{"appium":true}')
            return
        if self.path == '/devices':
            data = open(os.environ['DEVICES_FILE']).read().encode()
            self.send_response(200); self.send_header('Content-Type','application/json'); self.end_headers()
            self.wfile.write(data)
            return
        self.send_response(404); self.end_headers()
http.server.HTTPServer(('127.0.0.1', 7070), H).serve_forever()
PY
DEVICES_FILE="$DEVICES_FILE" python3 "$TMP/fake_server.py" &
SERVER_PID=$!
sleep 0.4
if ! curl -sf http://localhost:7070/status >/dev/null; then
    echo "FAIL: could not start fake HTTP server on :7070"
    exit 1
fi

REAL_UDID="00008130-000C58820232001C"
SIM_UDID="336627A3-C449-44C8-BC0D-7919BEA312C2"
cat > "$DEVICES_FILE" <<JSON
[
 {"udid":"$REAL_UDID","name":"Lajic Pajam iPhone 15 Pro","state":"Booted","isSimulator":false,"runtime":"iOS 26.6"},
 {"udid":"$SIM_UDID","name":"iPhone 17 Pro","state":"Booted","isSimulator":true,"runtime":"iOS 26.6"}
]
JSON

# --- Mock developer tools on PATH -------------------------------------------------
MOCK="$TMP/bin"
mkdir -p "$MOCK"
export PATH="$MOCK:$PATH"
unset CAJUN_WDA_PATH CAJUN_TEAM_ID CAJUN_DEVICE

XCODEBUILD_LOG="$TMP/xcodebuild.log"
export XCODEBUILD_LOG
cat > "$MOCK/xcodebuild" <<'SH'
#!/bin/bash
echo "$@" > "$XCODEBUILD_LOG"
dd=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -derivedDataPath) dd="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$dd" ] && mkdir -p "$dd/Build/Products/Debug-iphoneos/WebDriverAgentRunner-Runner.app"
[ -n "$dd" ] && mkdir -p "$dd/Build/Products/Debug-iphonesimulator/WebDriverAgentRunner-Runner.app"
echo "build done"
SH

XCRUN_LOG="$TMP/xcrun.log"
export XCRUN_LOG
cat > "$MOCK/xcrun" <<'SH'
#!/bin/bash
echo "$@" > "$XCRUN_LOG"
echo "ok"
exit 0
SH

GIT_LOG="$TMP/git.log"
export GIT_LOG
cat > "$MOCK/git" <<'SH'
#!/bin/bash
echo "$@" > "$GIT_LOG"
if [ "${1:-}" = "clone" ]; then
  dir="${@: -1}"
  mkdir -p "$dir/WebDriverAgent.xcodeproj"
fi
exit 0
SH

SECURITY_LOG="$TMP/security.log"
export SECURITY_LOG
cat > "$MOCK/security" <<'SH'
#!/bin/bash
echo "$@" > "$SECURITY_LOG"
if [ "${KEYCHAIN_DEV:-0}" = "1" ]; then
  echo "1) 1111111111111111111111111111111111111111 \"Apple Development: Cajun (ABCDE12345)\""
else
  echo "1) 2222222222222222222222222222222222222222 \"Developer ID Application: Cajun (ZZZZZ99999)\""
fi
SH

chmod +x "$MOCK/xcodebuild" "$MOCK/xcrun" "$MOCK/git" "$MOCK/security"

# --- Test 1: real device → build with signing team + install via devicectl -------
WDA="$TMP/wda"
mkdir -p "$WDA/WebDriverAgent.xcodeproj"
rm -f "$XCODEBUILD_LOG" "$XCRUN_LOG"
out=$(CAJUN_WDA_PATH="$WDA" CAJUN_TEAM_ID="ABCDE12345" "$CAJUNCTL" install-wda "$REAL_UDID" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] \
   && grep -q "WebDriverAgentRunner" "$XCODEBUILD_LOG" \
   && grep -q "id=$REAL_UDID" "$XCODEBUILD_LOG" \
   && grep -q "DEVELOPMENT_TEAM=ABCDE12345" "$XCODEBUILD_LOG" \
   && grep -q "CODE_SIGN_STYLE=Automatic" "$XCODEBUILD_LOG" \
   && grep -q "devicectl device install app" "$XCRUN_LOG" \
   && grep -q "Debug-iphoneos/WebDriverAgentRunner-Runner.app" "$XCRUN_LOG"; then
    pass "real device: builds with team+automatic signing, installs via devicectl"
else
    fail "real device flow (rc=$rc) xcodebuild=[$(tr '\n' ' ' < "$XCODEBUILD_LOG")] xcrun=[$(tr '\n' ' ' < "$XCRUN_LOG")]"
fi

# --- Test 2: real device with NO team ID → clean error, no build ------------------
rm -f "$XCODEBUILD_LOG"
out=$(CAJUN_WDA_PATH="$WDA" "$CAJUNCTL" install-wda "$REAL_UDID" 2>&1)
rc=$?
if [ "$rc" -ne 0 ] \
   && printf '%s' "$out" | grep -q "no Apple Development team ID" \
   && [ ! -f "$XCODEBUILD_LOG" ]; then
    pass "real device without team ID: fails fast before xcodebuild"
else
    fail "real device no-team (rc=$rc): $out"
fi

# --- Test 3: team ID auto-detected from keychain ----------------------------------
rm -f "$XCODEBUILD_LOG" "$XCRUN_LOG"
out=$(KEYCHAIN_DEV=1 CAJUN_WDA_PATH="$WDA" "$CAJUNCTL" install-wda "$REAL_UDID" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && grep -q "DEVELOPMENT_TEAM=ABCDE12345" "$XCODEBUILD_LOG"; then
    pass "real device: team ID auto-detected from keychain"
else
    fail "real device keychain-detect (rc=$rc): $out"
fi

# --- Test 4: simulator → no signing, install via simctl ----------------------------
rm -f "$XCODEBUILD_LOG" "$XCRUN_LOG"
out=$(CAJUN_WDA_PATH="$WDA" "$CAJUNCTL" install-wda "$SIM_UDID" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] \
   && grep -q "id=$SIM_UDID" "$XCODEBUILD_LOG" \
   && ! grep -q "DEVELOPMENT_TEAM" "$XCODEBUILD_LOG" \
   && grep -q "simctl install $SIM_UDID" "$XCRUN_LOG" \
   && grep -q "Debug-iphonesimulator/WebDriverAgentRunner-Runner.app" "$XCRUN_LOG"; then
    pass "simulator: builds unsigned, installs via simctl"
else
    fail "simulator flow (rc=$rc) xcodebuild=[$(tr '\n' ' ' < "$XCODEBUILD_LOG")] xcrun=[$(tr '\n' ' ' < "$XCRUN_LOG")]"
fi

# --- Test 5: missing source → clones WebDriverAgent first ---------------------------
WDA2="$TMP/wda2"   # does not exist yet
rm -f "$GIT_LOG" "$XCODEBUILD_LOG" "$XCRUN_LOG"
out=$(CAJUN_WDA_PATH="$WDA2" "$CAJUNCTL" install-wda "$SIM_UDID" 2>&1)
rc=$?
if [ "$rc" -eq 0 ] \
   && grep -q "clone" "$GIT_LOG" \
   && grep -q "appium/WebDriverAgent" "$GIT_LOG" \
   && [ -d "$WDA2/WebDriverAgent.xcodeproj" ] \
   && grep -q "simctl install $SIM_UDID" "$XCRUN_LOG"; then
    pass "missing source: clones appium/WebDriverAgent then proceeds"
else
    fail "clone flow (rc=$rc) git=[$(tr '\n' ' ' < "$GIT_LOG")]"
fi

# --- Test 6: usage lists install-wda -------------------------------------------------
HELP=$("$CAJUNCTL" 2>&1 || true)
if printf '%s' "$HELP" | grep -q "install-wda"; then
    pass "cajunctl usage lists install-wda"
else
    fail "cajunctl usage does not list install-wda"
fi

# --- Test 7: prints the three progress lines in order -------------------------------
rm -f "$XCODEBUILD_LOG" "$XCRUN_LOG"
out=$(CAJUN_WDA_PATH="$WDA" CAJUN_TEAM_ID="ABCDE12345" "$CAJUNCTL" install-wda "$REAL_UDID" 2>&1)
rc=$?
i1=$(printf '%s\n' "$out" | grep -nF "Building WDA..." | head -1 | cut -d: -f1)
i2=$(printf '%s\n' "$out" | grep -nF "Installing on device..." | head -1 | cut -d: -f1)
i3=$(printf '%s\n' "$out" | grep -nF "Done. Select device in CajunControl to connect." | head -1 | cut -d: -f1)
if [ "$rc" -eq 0 ] && [ -n "$i1" ] && [ -n "$i2" ] && [ -n "$i3" ] \
   && [ "$i1" -lt "$i2" ] && [ "$i2" -lt "$i3" ]; then
    pass "install-wda prints progress in order (Building WDA... → Installing on device... → Done. Select device in CajunControl to connect.)"
else
    fail "install-wda progress lines (rc=$rc, lines B=$i1 I=$i2 D=$i3): $(printf '%s\n' "$out" | grep -E 'Building WDA|Installing on device|Done\.' | tr '\n' '|')"
fi

# --- Summary ------------------------------------------------------------------------
echo ""
echo "== Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
