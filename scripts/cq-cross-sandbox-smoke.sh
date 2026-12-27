#!/usr/bin/env bash
# Verify cq sharing: propose as sandbox A, approve, query as sandbox B (separate local DB paths).
# Requires: cq on PATH, CQ_ADDR, CQ_API_KEY (or --bootstrap-key for local dev only),
#           CQ_REVIEWER_USERNAME, CQ_REVIEWER_PASSWORD (for approval).
# Optional: --start-server runs scripts/cq-server-up.sh first.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
START_SERVER=false
BOOTSTRAP_KEY=false
DOMAIN="osshq-smoke-$(date +%s)"
TMP="${TMPDIR:-/tmp}/cq-smoke-$$"
mkdir -p "$TMP"
API_KEY_FILE="$TMP/api-key"
umask 077

usage() {
  echo "Usage: $0 [--start-server] [--bootstrap-key]" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --start-server) START_SERVER=true ;;
    --bootstrap-key) BOOTSTRAP_KEY=true ;;
    -h | --help) usage ;;
    *) echo "unknown arg: $1" >&2; usage ;;
  esac
  shift
done

command -v cq >/dev/null || { echo "cq not on PATH" >&2; exit 1; }
command -v curl >/dev/null || { echo "curl required" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 required" >&2; exit 1; }

REVIEWER_USER="${CQ_REVIEWER_USERNAME:-}"
REVIEWER_PASS="${CQ_REVIEWER_PASSWORD:-}"

if $START_SERVER; then
  "$ROOT/scripts/cq-server-up.sh"
  ENV_FILE="${CQ_SERVER_STATE_DIR:-$ROOT/.context/tmp/cq-server}/cq-server.env"
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  CQ_ADDR="${CQ_ADDR:-http://127.0.0.1:${CQ_PORT:-3000}}"
  REVIEWER_USER="${CQ_REVIEWER_USERNAME:-$REVIEWER_USER}"
  REVIEWER_PASS="${CQ_REVIEWER_PASSWORD:-$REVIEWER_PASS}"
  BOOTSTRAP_KEY=true
fi

: "${CQ_ADDR:?CQ_ADDR unset}"
: "${REVIEWER_USER:?CQ_REVIEWER_USERNAME unset}"
: "${REVIEWER_PASS:?CQ_REVIEWER_PASSWORD unset}"

load_api_key_file() {
  if [[ -n "${CQ_API_KEY:-}" ]]; then
    printf '%s' "$CQ_API_KEY" >"$API_KEY_FILE"
    unset CQ_API_KEY
  elif [[ -f "$API_KEY_FILE" ]]; then
    :
  else
    return 1
  fi
}

if ! load_api_key_file; then
  if ! $BOOTSTRAP_KEY; then
    echo "CQ_API_KEY unset; create a key in the cq dashboard and export it, or pass --bootstrap-key (local dev only)" >&2
    exit 1
  fi
  JWT="$(curl -sf -X POST "$CQ_ADDR/api/v1/auth/login" \
    -H 'Content-Type: application/json' \
    -d "{\"username\":\"$REVIEWER_USER\",\"password\":\"$REVIEWER_PASS\"}" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')"
  curl -sf -X POST "$CQ_ADDR/api/v1/users/me/api-keys" \
    -H "Authorization: Bearer $JWT" \
    -H 'Content-Type: application/json' \
    -d '{"name":"osshq-smoke","ttl":"7d"}' \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])' >"$API_KEY_FILE"
  KEY_OUT="${CQ_SERVER_STATE_DIR:-$ROOT/.context/tmp/cq-server}/cq-agent-api-key"
  install -m 600 "$API_KEY_FILE" "$KEY_OUT"
  echo "wrote agent API key to $KEY_OUT — copy into Infisical/Conductor secrets, then delete the file."
fi

reviewer_jwt() {
  curl -sf -X POST "$CQ_ADDR/api/v1/auth/login" \
    -H 'Content-Type: application/json' \
    -d "{\"username\":\"$REVIEWER_USER\",\"password\":\"$REVIEWER_PASS\"}" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])'
}

approve_unit() {
  local unit_id="$1"
  local jwt
  jwt="$(reviewer_jwt)"
  curl -sf -X POST "$CQ_ADDR/api/v1/review/${unit_id}/approve" \
    -H "Authorization: Bearer $jwt" \
    -H 'Content-Type: application/json' \
    -d '{}' >/dev/null
}

cq_env() {
  local db="$1"
  shift
  CQ_ADDR="$CQ_ADDR" CQ_API_KEY="$(<"$API_KEY_FILE")" CQ_LOCAL_DB_PATH="$db" "$@"
}

rm -f "${TMP}"/sandbox-*.db
PROP="$(cq_env "$TMP/sandbox-a.db" cq propose --domain "$DOMAIN" \
  --summary "oss-hq cross-sandbox smoke" \
  --detail "Safe to delete; created by scripts/cq-cross-sandbox-smoke.sh" \
  --action "ignore" \
  --format json 2>"$TMP/propose.stderr")"
KU_ID="$(echo "$PROP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])')"
TIER="$(echo "$PROP" | python3 -c 'import json,sys; print(json.load(sys.stdin)["tier"])')"

if [[ "$TIER" != "private" ]]; then
  echo "expected remote private tier, got $TIER; stderr:" >&2
  cat "$TMP/propose.stderr" >&2
  exit 1
fi

BEFORE="$(cq_env "$TMP/sandbox-b.db" cq query --domain "$DOMAIN" --format json)"
if [[ "$BEFORE" != "[]" ]]; then
  echo "query before approve should be empty, got: $BEFORE" >&2
  exit 1
fi

approve_unit "$KU_ID"

AFTER="$(cq_env "$TMP/sandbox-b2.db" cq query --domain "$DOMAIN" --format json)"
echo "$AFTER" | python3 -c "
import json,sys
rows=json.load(sys.stdin)
assert len(rows)==1, rows
assert rows[0]['id']=='$KU_ID', rows
"
rm -f "$API_KEY_FILE"
echo "ok: $KU_ID visible across sandboxes for domain $DOMAIN"