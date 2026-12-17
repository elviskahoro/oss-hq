#!/usr/bin/env bash
# Exercises entire_install from conductor-startup-script-cloud.sh (issue #290)
# against the real GitHub API and install.entire.com CDN: fresh install,
# upgrade of an older binary, reuse of a current one, and fallback to
# ENTIRE_PIN when the latest lookup fails. Run on RWX:
#   rwx sandbox exec -- bash scripts/entire-install-test.sh
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/conductor-startup-script-cloud.sh"
T="$(mktemp -d)"
trap 'rm -rf "${T}"' EXIT
export HOME="${T}/home" LOCAL_BIN="${T}/bin" WORK="${T}/work"
mkdir -p "${HOME}" "${LOCAL_BIN}" "${WORK}"
export PATH="${LOCAL_BIN}:${PATH}"
RESULTS=""
FAILS=0
ok() { echo "ok   - $*"; }
bad() { echo "FAIL - $*"; FAILS=1; }

# Pull in only the helpers and the entire stage (the script runs everything on source).
log() { echo "[startup] $*"; }
for fn in record note_placement install_bin checksum_verify; do
  eval "$(sed -n "/^${fn}() {/,/^}/p" "${SRC}")"
done
eval "$(sed -n '/^# --- entire (Entire.io CLI)/,/^# --- uv ---/p' "${SRC}" | sed '$d')"

ver() { entire version 2>&1 | sed -n 's/^Entire CLI \([0-9][0-9.]*\).*/\1/p' | head -1; }
last_row() { printf '%s\n' "${RESULTS}" | grep ' entire |' | tail -1; }
reset() { rm -f "${LOCAL_BIN}"/entire "${LOCAL_BIN}"/git-remote-entire; hash -r; RESULTS=""; }

LATEST="$(entire_latest_version)" || { echo "cannot resolve latest"; exit 1; }
echo "latest=${LATEST} pin=${ENTIRE_PIN}"

# 1. fresh install -> latest, PASS
reset
entire_install
[[ "$(ver)" == "${LATEST}" ]] && last_row | grep -q '| PASS |' && ok "fresh install is latest ${LATEST}" || bad "fresh install: $(ver) / $(last_row)"

# 2. current binary is reused
RESULTS=""
entire_install
last_row | grep -q 'reused' && ok "current version reused" || bad "reuse: $(last_row)"

# 3. older binary is upgraded
reset
printf '#!/bin/sh\necho "Entire CLI 0.12.1 (stub)"\n' >"${LOCAL_BIN}/entire"
printf '#!/bin/sh\nexit 0\n' >"${LOCAL_BIN}/git-remote-entire"
chmod +x "${LOCAL_BIN}"/entire "${LOCAL_BIN}"/git-remote-entire
entire_install
[[ "$(ver)" == "${LATEST}" ]] && last_row | grep -q '| PASS |' && ok "0.12.1 upgraded to ${LATEST}" || bad "upgrade: $(ver) / $(last_row)"

# 4. lookup failure -> fallback pin + WARN
reset
ENTIRE_RELEASES_API="http://127.0.0.1:1/none" entire_install
[[ "$(ver)" == "${ENTIRE_PIN}" ]] && last_row | grep -q '| WARN |.*fallback pin' && ok "lookup failure falls back to ${ENTIRE_PIN} with WARN" || bad "fallback: $(ver) / $(last_row)"

# 5-7. entire_auth with a stub entire (no network, fake token)
eval "$(sed -n '/^entire_auth() {/,/^}/p' "${SRC}")"
last_auth() { printf '%s\n' "${RESULTS}" | grep ' entire-auth |' | tail -1; }
reset
printf '#!/bin/sh\n[ "$1 $2" = "auth status" ] && [ "$ENTIRE_TOKEN" = "ent_svc_fake" ] && exit 0\nexit 1\n' >"${LOCAL_BIN}/entire"
chmod +x "${LOCAL_BIN}/entire"
mkdir -p "${T}/repo" && git -C "${T}/repo" init -q && git -C "${T}/repo" remote add origin https://github.com/some-owner/r.git
cd "${T}/repo"
unset ENTIRE_TOKEN
ENTIRE_TOKEN_SOME_OWNER=ent_svc_fake entire_auth
last_auth | grep -q '| PASS |' && [[ "$(stat -c %a "${HOME}/.config/entire/env")" == 600 ]] && grep -q 'config/entire/env' "${HOME}/.bashrc" && ok "owner token mapped, validated, persisted 0600" || bad "auth map: $(last_auth)"
last_auth | grep -q 'ent_svc_fake' && bad "token leaked into summary" || ok "token not in summary"
RESULTS=""; unset ENTIRE_TOKEN; rm -rf "${HOME}/.config/entire"
entire_auth
last_auth | grep -q '| WARN |.*not set' && ok "no token -> WARN" || bad "no token: $(last_auth)"
cd - >/dev/null

exit "${FAILS}"
