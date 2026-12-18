#!/usr/bin/env bash
# Exercises beacon_install from conductor-startup-script-cloud.sh against the real
# GitHub release: fresh install, reuse, and fallback to BEACON_PIN when the latest
# lookup fails. Run on RWX: rwx sandbox exec -- bash scripts/beacon-install-test.sh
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
log() { echo "[startup] $*"; }
for fn in record note_placement install_bin checksum_verify version_ge; do
  eval "$(sed -n "/^${fn}() {/,/^}/p" "${SRC}")"
done
eval "$(sed -n '/^# --- beacon (Asymptote/,/^# --- gtm CLIs/p' "${SRC}" | sed '$d')"
last_row() { printf '%s\n' "${RESULTS}" | grep ' beacon |' | tail -1; }

LATEST="$(beacon_latest_version)" || { echo "cannot resolve latest"; exit 1; }
beacon_install
last_row | grep -q '| PASS |' && command -v beacon-vector >/dev/null && ok "fresh install ${LATEST}" || bad "fresh: $(last_row)"
RESULTS=""
beacon_install
last_row | grep -q 'reused' && ok "current version reused" || bad "reuse: $(last_row)"
rm -f "${LOCAL_BIN}"/beacon*
hash -r
RESULTS=""
BEACON_RELEASES_API="http://127.0.0.1:1/none" beacon_install
last_row | grep -q '| WARN |.*fallback pin' && ok "lookup failure falls back to ${BEACON_PIN}" || bad "fallback: $(last_row)"
RESULTS=""
BEACON_OTLP_ENDPOINT="https://api.axiom.co" BEACON_OTLP_HEADERS="BEACON_OTLP_HEADERS=junk" beacon_check_dataset
printf '%s\n' "${RESULTS}" | grep -q 'beacon-setup |.*WARN\|WARN |.*beacon-setup' && ok "malformed OTLP headers warn" || bad "headers: ${RESULTS}"
exit "${FAILS}"
