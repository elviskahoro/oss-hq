#!/usr/bin/env bash
# Extracts fetch_cdp.py / download_chrome.py from the heredocs embedded in
# rwx-package.yml and exercises fetch_cdp against a local mock CDP endpoint.
# No network beyond loopback.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# YAML block scalars indent content by 6 spaces in this file; strip exactly that.
extract() {
  awk -v o_marker="$1" -v c_marker="$2" 'index($0, o_marker) {f=1; next} index($0, c_marker) {f=0} f' \
    "$here/rwx-package.yml" | sed 's/^      //'
}
extract '>>> fetch-cdp.py' '<<< fetch-cdp.py' > "$tmp/fetch_cdp.py"
extract '>>> download-chrome.py' '<<< download-chrome.py' > "$tmp/download_chrome.py"
python3 -m py_compile "$tmp/fetch_cdp.py" "$tmp/download_chrome.py"

cat > "$tmp/mock_cdp.py" <<'PYEOF'
import json, sys, time
from http.server import BaseHTTPRequestHandler, HTTPServer

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        body = json.dumps({"webSocketDebuggerUrl": "ws://127.0.0.1:9223/devtools/browser/test-id"}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

server = HTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
try:
    server.handle_request()
except Exception:
    pass
time.sleep(0.2)
PYEOF

python3 "$tmp/mock_cdp.py" > "$tmp/port.txt" &
mock_pid=$!
trap 'kill $mock_pid 2>/dev/null || true; rm -rf "$tmp"' EXIT
for _ in $(seq 1 50); do
  [ -s "$tmp/port.txt" ] && break
  sleep 0.1
done
port="$(cat "$tmp/port.txt")"
[ -n "$port" ] || { echo "error: mock CDP server did not start" >&2; exit 1; }

ws="$(python3 "$tmp/fetch_cdp.py" "$port" 10)"
[ "$ws" = "ws://127.0.0.1:9223/devtools/browser/test-id" ] || {
  echo "error: fetch_cdp printed '$ws'" >&2; exit 1;
}
wait "$mock_pid"

# Dead port must fail (nonzero) after its timeout, not hang or print a URL.
if python3 "$tmp/fetch_cdp.py" 1 1 >/dev/null 2>&1; then
  echo "error: fetch_cdp succeeded against a dead port" >&2; exit 1
fi
echo "fetch-cdp mock test ok: $ws"
