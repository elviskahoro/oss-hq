#!/usr/bin/env bash
# Start a self-hosted cq server (ghcr.io/mozilla-ai/cq/server) with a persistent data dir.
# Writes server secrets and optional reviewer password to STATE_DIR/cq-server.env (never commit).
# See skills/cq/SKILL.md ("Sharing KUs across sandboxes").
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_DIR="${CQ_SERVER_STATE_DIR:-$ROOT/.context/tmp/cq-server}"
ENV_FILE="$STATE_DIR/cq-server.env"
CONTAINER_NAME="${CQ_SERVER_CONTAINER:-osshq-cq-server}"
IMAGE="${CQ_SERVER_IMAGE:-ghcr.io/mozilla-ai/cq/server:latest}"
PORT="${CQ_PORT:-3000}"
REVIEWER_USER="${CQ_REVIEWER_USERNAME:-osshq-reviewer}"

VOLUME_NAME="${CQ_SERVER_VOLUME:-osshq-cq-data}"
mkdir -p "$STATE_DIR"

if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
fi

if [[ -z "${CQ_JWT_SECRET:-}" || -z "${CQ_API_KEY_PEPPER:-}" ]]; then
  CQ_JWT_SECRET="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
  CQ_API_KEY_PEPPER="$(python3 -c 'import secrets; print(secrets.token_hex(16))')"
  REVIEWER_PASS="$(python3 -c 'import secrets; print(secrets.token_urlsafe(24))')"
  umask 077
  cat >"$ENV_FILE" <<EOF
CQ_JWT_SECRET=$CQ_JWT_SECRET
CQ_API_KEY_PEPPER=$CQ_API_KEY_PEPPER
CQ_REVIEWER_USERNAME=$REVIEWER_USER
CQ_REVIEWER_PASSWORD=$REVIEWER_PASS
EOF
  chmod 600 "$ENV_FILE"
  echo "Wrote server secrets to $ENV_FILE (reviewer: $REVIEWER_USER)."
else
  REVIEWER_PASS="${CQ_REVIEWER_PASSWORD:?CQ_REVIEWER_PASSWORD missing in $ENV_FILE}"
fi

DOCKER="${DOCKER:-docker}"
if ! command -v "$DOCKER" >/dev/null; then
  echo "docker required to run the cq server" >&2
  exit 1
fi
if ! $DOCKER info >/dev/null 2>&1; then
  DOCKER="sudo docker"
fi

$DOCKER rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
$DOCKER run -d --name "$CONTAINER_NAME" -p "${PORT}:3000" \
  -e "CQ_JWT_SECRET=$CQ_JWT_SECRET" \
  -e "CQ_API_KEY_PEPPER=$CQ_API_KEY_PEPPER" \
  -e CQ_DB_PATH=/data/cq.db \
  -e CQ_PORT=3000 \
  -v "${VOLUME_NAME}:/data" \
  "$IMAGE" >/dev/null

ADDR="http://127.0.0.1:${PORT}"
for _ in $(seq 1 30); do
  if curl -sf "$ADDR/api/v1/health" >/dev/null; then
    $DOCKER exec "$CONTAINER_NAME" /app/.venv/bin/python -c "
import bcrypt, sqlite3
user = '${REVIEWER_USER}'
pw = '${REVIEWER_PASS}'
h = bcrypt.hashpw(pw.encode(), bcrypt.gensalt()).decode()
c = sqlite3.connect('/data/cq.db')
try:
    c.execute(
        \"INSERT INTO users (username, password_hash, created_at) VALUES (?, ?, datetime('now'))\",
        (user, h),
    )
    c.commit()
except sqlite3.IntegrityError:
    c.execute('UPDATE users SET password_hash = ? WHERE username = ?', (h, user))
    c.commit()
" >/dev/null
    echo "cq server ready at $ADDR"
    echo "Reviewer login (dashboard + JWT approval): $REVIEWER_USER / (see $ENV_FILE)"
    echo "Export for sandboxes: CQ_ADDR=$ADDR and CQ_API_KEY from the dashboard or cq-cross-sandbox-smoke.sh --bootstrap-key"
    exit 0
  fi
  sleep 1
done

echo "cq server did not become healthy" >&2
$DOCKER logs "$CONTAINER_NAME" 2>&1 | tail -20 >&2
exit 1