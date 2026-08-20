#!/bin/bash
# Behavioral tests for WDA "not installed" session-creation handling.
#
# Compiles the REAL Sources/Core/WDAController.swift + CajunControlConfig.swift
# with a Foundation-only test main (tests/wda_not_installed_src/main.swift) and
# drives a fake Appium server on :4723 to assert:
#   - "not installed"/"bundle not found" session errors throw wdaNotInstalled
#     and are NOT retried (exactly one POST /session, no 5s retry sleep)
#   - generic session failures still retry (two POSTs)
#   - success still returns a session id
#
# Requires swiftc (run on the Mac — no device/simulator needed).
# Usage: ./tests/wda_not_installed_test.sh
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$SCRIPT_DIR/.."
SRC="$ROOT/Sources/Core"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cajun_wda_not_installed_test.XXXXXX")"
APPIUM_PID=""
cleanup() {
  [ -n "$APPIUM_PID" ] && kill "$APPIUM_PID" 2>/dev/null
  rm -rf "$TMP"
}
trap cleanup EXIT

# --- Fake Appium on :4723 -------------------------------------------------------
# Switches behavior via the mode file (not_installed / generic / success) and
# counts POST /session requests in the count file.
MODE_FILE="$TMP/mode"
COUNT_FILE="$TMP/count"
export MODE_FILE COUNT_FILE
printf 'success\n' > "$MODE_FILE"
printf '0\n' > "$COUNT_FILE"
cat > "$TMP/fake_appium.py" <<'PY'
import http.server, json, os

MODE_FILE = os.environ['MODE_FILE']
COUNT_FILE = os.environ['COUNT_FILE']

def bump():
    n = 0
    try:
        with open(COUNT_FILE) as f:
            n = int(f.read() or 0)
    except Exception:
        pass
    with open(COUNT_FILE, 'w') as f:
        f.write(str(n + 1))

def read_mode():
    try:
        with open(MODE_FILE) as f:
            return f.read().strip() or 'success'
    except Exception:
        return 'success'

class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        self.wfile.write(b'{}')
    def do_POST(self):
        length = int(self.headers.get('Content-Length', 0))
        self.rfile.read(length)
        bump()
        mode = read_mode()
        if mode == 'not_installed':
            msg = "Failed to launch application com.cajun.wdarunner.xctrunner: The application is not installed"
            status = 500
        elif mode == 'generic':
            msg = "Some other transient failure happened"
            status = 500
        else:
            msg = None
            status = 200
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.end_headers()
        if msg is None:
            self.wfile.write(json.dumps({"value": {"sessionId": "test-session-abc", "capabilities": {}}}).encode())
        else:
            self.wfile.write(json.dumps({"value": {"error": "session not created", "message": msg}}).encode())

http.server.HTTPServer(('127.0.0.1', 4723), H).serve_forever()
PY

python3 "$TMP/fake_appium.py" &
APPIUM_PID=$!
for _ in $(seq 1 20); do
  curl -sf http://127.0.0.1:4723/ >/dev/null 2>&1 && break
  sleep 0.2
done

# --- Compile the test against the real sources ----------------------------------
# Swift 5 language mode on purpose: the harness must build on any Xcode 15+ box,
# and strict-Swift-6 data-race errors in the harness scaffolding are noise here.
if ! swiftc -swift-version 5 -o "$TMP/runner" \
    "$SRC/WDAController.swift" \
    "$SRC/CajunControlConfig.swift" \
    "$SCRIPT_DIR/wda_not_installed_src/main.swift" 2>"$TMP/build.err"; then
  echo "FAIL: swiftc build failed"
  cat "$TMP/build.err"
  exit 1
fi

# Isolate config reads (~/.cajuncontrol) so the test never touches real settings.
mkdir -p "$TMP/home"
out=$(HOME="$TMP/home" timeout 90 "$TMP/runner" "$TMP" 2>&1)
rc=$?
echo "$out"

echo ""
PASS=$(printf '%s\n' "$out" | grep -c '^PASS:')
FAIL=$(printf '%s\n' "$out" | grep -c '^FAIL:')
echo "== Results: $PASS passed, $FAIL failed (test exit=$rc)"
[ "$FAIL" -eq 0 ] && [ "$rc" -eq 0 ]
