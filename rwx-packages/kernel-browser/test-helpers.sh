#!/usr/bin/env bash
# Extracts the kernel-api.py heredoc embedded in rwx-package.yml (between the
# >>> kernel-api.py / <<< kernel-api.py markers) and exercises create/delete
# against a local mock Kernel API. No network, no real API key.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# YAML block scalars indent content by 6 spaces in this file; strip exactly that.
awk '/>>> kernel-api.py/{f=1; next} /<<< kernel-api.py/{f=0} f' \
  "$here/rwx-package.yml" | sed 's/^      //' > "$tmp/kernel_api.py"
python3 -m py_compile "$tmp/kernel_api.py"

cat > "$tmp/mock.py" <<'PYEOF'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer

seen = {"creates": [], "deletes": []}

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _json(self, code, obj):
        body = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
    def do_POST(self):
        assert self.headers["Authorization"] == "Bearer test-key", self.headers.get("Authorization")
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        seen["creates"].append(payload)
        self._json(200, {
            "session_id": "sess_test123",
            "cdp_ws_url": "wss://cdp.example/sess_test123",
            "browser_live_view_url": "https://live.example/sess_test123",
        })
    def do_DELETE(self):
        seen["deletes"].append(self.path)
        if self.path != "/browsers/sess_test123":
            self._json(404, {"error": "not found"}); return
        self.send_response(204); self.send_header("Content-Length", "0"); self.end_headers()

server = HTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
try:
    server.handle_request()  # POST /browsers
    server.handle_request()  # DELETE /browsers/sess_test123
    server.handle_request()  # DELETE again -> mock 404 path is not hit; client treats 404 ok separately
except Exception:
    pass
with open(sys.argv[1], "w") as f:
    json.dump(seen, f)
PYEOF

python3 "$tmp/mock.py" "$tmp/seen.json" > "$tmp/port.txt" &
mock_pid=$!
trap 'kill $mock_pid 2>/dev/null || true; rm -rf "$tmp"' EXIT
for _ in $(seq 1 50); do
  [ -s "$tmp/port.txt" ] && break
  sleep 0.1
done
port="$(cat "$tmp/port.txt")"
[ -n "$port" ] || { echo "error: mock server did not start" >&2; exit 1; }

export KERNEL_API_KEY=test-key
export KERNEL_API_BASE_URL="http://127.0.0.1:$port"
export KERNEL_SESSION_FILE="$tmp/session.json"
export KERNEL_STEALTH=true KERNEL_HEADLESS=false KERNEL_TIMEOUT_SECONDS=1800
export KERNEL_START_URL="https://example.com" KERNEL_PROFILE_NAME="prof-1" KERNEL_SESSION_NAME="sess-name"

sid="$(python3 "$tmp/kernel_api.py" create)"
[ "$sid" = "sess_test123" ] || { echo "error: create printed '$sid', want sess_test123" >&2; exit 1; }
python3 - "$tmp/session.json" <<'PYEOF'
import json, sys
s = json.load(open(sys.argv[1]))
assert s["cdp_ws_url"] == "wss://cdp.example/sess_test123", s
assert s["browser_live_view_url"] == "https://live.example/sess_test123", s
PYEOF

python3 "$tmp/kernel_api.py" delete "$sid"
# delete of an unknown id (mock 404) must also succeed
python3 "$tmp/kernel_api.py" delete "sess_unknown"

wait "$mock_pid"
python3 - "$tmp/seen.json" <<'PYEOF'
import json, sys
seen = json.load(open(sys.argv[1]))
creates = seen["creates"]
assert len(creates) == 1, seen
payload = creates[0]
assert payload["stealth"] is True and payload["headless"] is False, payload
assert payload["timeout_seconds"] == 1800, payload
assert payload["start_url"] == "https://example.com", payload
assert payload["profile"] == {"name": "prof-1"}, payload
assert payload["name"] == "sess-name", payload
assert seen["deletes"][:2] == ["/browsers/sess_test123", "/browsers/sess_unknown"], seen
print("kernel-api mock test ok:", payload, seen["deletes"])
PYEOF
