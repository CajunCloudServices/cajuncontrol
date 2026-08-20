#!/bin/bash
# cajunctl reconnect — behavioral tests for real-device Appium session creation.
# Verifies step: "Create Appium session (POST to localhost:4723/session with
# usePreinstalledWDA:true)".
#
# Runs standalone with NO Mac/Xcode/simulator required: a fake HTTP API on :7070
# serves /status + /devices, a fake Appium server on :4723 records the session
# POST body, and PATH is shadowed with a mock xcrun so we can assert NO manual
# devicectl WDA launch happens (the driver owns the launch on iOS 26).
#
# Usage: ./tests/reconnect_test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CAJUNCTL="$SCRIPT_DIR/../cajunctl"

PASS=0
FAIL=0
pass() { echo "PASS: $1"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $1"; FAIL=$((FAIL + 1)); }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cajun_reconnect_test.XXXXXX")"
SERVER_PID=""
APPIUM_PID=""
cleanup() {
  [ -n "$SERVER_PID" ] && kill "$SERVER_PID" 2>/dev/null
  [ -n "$APPIUM_PID" ] && kill "$APPIUM_PID" 2>/dev/null
  rm -rf "$TMP"
}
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

# --- Fake Appium on :4723 — records the POST /session body -----------------------
APPIUM_LOG="$TMP/appium.log"
export APPIUM_LOG
cat > "$TMP/fake_appium.py" <<'PY'
import http.server, json, os
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        length = int(self.headers.get('Content-Length', 0))
        body = self.rfile.read(length).decode('utf-8', 'replace')
        with open(os.environ['APPIUM_LOG'], 'a') as f:
            f.write("PATH %s\n" % self.path)
            f.write("BODY %s\n" % body)
        resp = json.dumps({"value": {"sessionId": "test-session-123", "capabilities": {}}}).encode()
        self.send_response(200); self.send_header('Content-Type','application/json'); self.end_headers()
        self.wfile.write(resp)
http.server.HTTPServer(('127.0.0.1', 4723), H).serve_forever()
PY

DEVICES_FILE="$DEVICES_FILE" python3 "$TMP/fake_server.py" &
SERVER_PID=$!
APPIUM_LOG="$APPIUM_LOG" python3 "$TMP/fake_appium.py" &
APPIUM_PID=$!
sleep 0.5
if ! curl -sf http://localhost:7070/status >/dev/null; then
    echo "FAIL: could not start fake HTTP server on :7070"
    exit 1
fi
if ! curl -sf http://localhost:4723/ >/dev/null 2>&1; then :; fi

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
unset CAJUN_DEVICE

XCRUN_LOG="$TMP/xcrun.log"
export XCRUN_LOG
cat > "$MOCK/xcrun" <<'SH'
#!/bin/bash
echo "$@" > "$XCRUN_LOG"
echo "ok"
exit 0
SH
chmod +x "$MOCK/xcrun"

# Isolates ~/.cajuncontrol/config.json per sub-test
set_home() {
  local home="$1"
  rm -rf "$home"
  mkdir -p "$home"
  export HOME="$home"
}

# --- Test 1: real device → Appium session only, NO manual devicectl launch ----------
set_home "$TMP/home1"
mkdir -p "$TMP/home1/.cajuncontrol"
printf '{"wdaBundleId":"com.cajun.wdarunner.xctrunner"}\n' > "$TMP/home1/.cajuncontrol/config.json"
rm -f "$XCRUN_LOG" "$APPIUM_LOG"
out=$(timeout 30 "$CAJUNCTL" reconnect "$REAL_UDID" 2>&1)
rc=$?
sleep 1.5   # session POST is backgrounded — give the fake Appium a moment to record it
ok=1
[ -f "$XCRUN_LOG" ] && ok=0   # no manual xcrun devicectl launch — the driver owns it
grep -q "BODY" "$APPIUM_LOG" 2>/dev/null || ok=0
if [ "$rc" -eq 0 ] \
   && [ "$ok" -eq 1 ] \
   && python3 - "$APPIUM_LOG" "$REAL_UDID" <<'PY'
import json, sys
raw = open(sys.argv[1]).read()
if 'PATH /session' not in raw:
    sys.exit(1)
body = raw.split('BODY ', 1)[1].strip()
caps = json.loads(body)['capabilities']['alwaysMatch']
want = {
    'platformName': 'iOS',
    'appium:automationName': 'XCUITest',
    'appium:udid': sys.argv[2],
    'appium:usePreinstalledWDA': True,
    'appium:updatedWDABundleId': 'com.cajun.wdarunner.xctrunner',
    'appium:updatedWDABundleIdSuffix': '',
}
for k, v in want.items():
    if caps.get(k) != v:
        sys.exit(1)
PY
then
    pass "real device: POSTs /session with usePreinstalledWDA:true, no manual devicectl launch"
else
    fail "real device reconnect (rc=$rc) xcrun-log-exists=$([ -f "$XCRUN_LOG" ] && echo yes || echo no) appium=[$(tr '\n' ' ' < "$APPIUM_LOG" 2>/dev/null)] out=[$out]"
fi

# --- Test 2: missing config → falls back to the standard WDA runner bundle ----------
set_home "$TMP/home2"
rm -f "$XCRUN_LOG" "$APPIUM_LOG"
out=$(timeout 30 "$CAJUNCTL" reconnect "$REAL_UDID" 2>&1)
rc=$?
sleep 1.5
if [ "$rc" -eq 0 ] \
   && [ ! -f "$XCRUN_LOG" ] \
   && python3 - "$APPIUM_LOG" <<'PY'
import json, sys
raw = open(sys.argv[1]).read()
if 'PATH /session' not in raw:
    sys.exit(1)
body = raw.split('BODY ', 1)[1].strip()
caps = json.loads(body)['capabilities']['alwaysMatch']
sys.exit(0 if caps.get('appium:updatedWDABundleId') == 'com.facebook.WebDriverAgentRunner.xctrunner' else 1)
PY
then
    pass "real device without config.json: defaults to com.facebook.WebDriverAgentRunner.xctrunner, no manual launch"
else
    fail "default bundle fallback (rc=$rc) xcrun-log-exists=$([ -f "$XCRUN_LOG" ] && echo yes || echo no) appium=[$(tr '\n' ' ' < "$APPIUM_LOG" 2>/dev/null)] out=[$out]"
fi

# --- Test 3: simulator → short-circuits, no launch, no session ---------------------
set_home "$TMP/home3"
rm -f "$XCRUN_LOG" "$APPIUM_LOG"
out=$(timeout 30 "$CAJUNCTL" reconnect "$SIM_UDID" 2>&1)
rc=$?
sleep 1
if [ "$rc" -eq 0 ] \
   && printf '%s' "$out" | grep -q "only needed for real devices" \
   && [ ! -f "$XCRUN_LOG" ] \
   && [ ! -f "$APPIUM_LOG" ]; then
    pass "simulator: short-circuits with guidance, no WDA launch, no session POST"
else
    fail "simulator reconnect (rc=$rc) xcrun-log-exists=$([ -f "$XCRUN_LOG" ] && echo yes || echo no) appium-log-exists=$([ -f "$APPIUM_LOG" ] && echo yes || echo no) out=[$out]"
fi

# --- Test 4: reconnect listed in usage ----------------------------------------------
HELP=$("$CAJUNCTL" 2>&1 || true)
if printf '%s' "$HELP" | grep -q "reconnect"; then
    pass "cajunctl usage lists reconnect"
else
    fail "cajunctl usage does not list reconnect"
fi

# --- Summary ------------------------------------------------------------------------
echo ""
echo "== Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
