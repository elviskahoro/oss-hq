#!/usr/bin/env bash
# Pin-sync validation for the workspace startup provisioning pins.
#
# The roborev version (pinned in rwx-packages/roborev/rwx-package.yml), the uv pin and the
# RESEND/ENTIRE pins are checked here. Sync surfaces:
#   1. roborev: rwx-packages/roborev ROBOREV_VERSION == envs/repackage's
#      [build.roborev] version == envs/floxhub-provision's roborev.version
#   4. startup-script paste-safety (no triple-quotes / line-continuations)
#   5. uv: UV_PIN == envs/prebuilt == envs/floxhub-provision uv.version
#   6. RESEND_PIN exact x.y.z + hex-64 sha256s
#   9. ENTIRE_PIN (issues #91, #290): fallback pin, exactly x.y.z. The four
#      ENTIRE_SHA256_<platform> constants must all be present and hex-64; a
#      missing constant makes the runtime install fail closed on that
#      platform, so the CI check is presence-and-shape, not cross-check.
#
# The former checks that cross-compared two in-repo scripts
# (conductor-cloud-install.sh vs conductor-startup-script.sh, before they
# merged into the single startup script) died with that merge: one file is
# now the only in-repo pin home. The remaining sync surfaces are the Flox
# manifests (checks 1, 5). (gtm-sdk's
# former conductor-workspace-setup.sh sibling died with that repo's
# retirement of the script, gtm-sdk#944 — nothing to sync there anymore.)
#
# No process substitution anywhere (gtm-sdk#279 — same rule as every other
# provisioning script in this repo).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
STARTUP="${REPO_ROOT}/scripts/conductor-startup-script-cloud.sh"
REPACKAGE_MANIFEST="${REPO_ROOT}/envs/repackage/.flox/env/manifest.toml"
PROVISION_MANIFEST="${REPO_ROOT}/envs/floxhub-provision/.flox/env/manifest.toml"
PREBUILT_MANIFEST="${REPO_ROOT}/envs/prebuilt/.flox/env/manifest.toml"

WORK="$(mktemp -d)"
cleanup() { rm -rf "${WORK}"; }
# EXIT does the cleanup; the signal traps exit with the conventional codes
# instead — a cleanup-only trap lets bash resume the script with WORK
# already deleted, and the next redirect into WORK then dies confusingly
# under set -e (the same finding fixed in the generic setup script).
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

log() { printf '[validate-pins] %s\n' "$*"; }
FAILED=0

fail() { # <check> <detail>
  FAILED=1
  log "FAIL  $1 — $2"
}
pass() { log "PASS  $1 — $2"; }

# The [build.roborev] manifest section (up to the next table header).
awk 'BEGIN { f = 0 } /^\[build\.roborev\]$/ { f = 1; next } /^\[/ { f = 0 } f' \
  "${REPACKAGE_MANIFEST}" >"${WORK}/repackage_section"

# 1. roborev version: roborev now runs only as an RWX task (issue #185), so
# the elviskahoro/roborev package is its pin home; the Flox manifests must still agree.
RWX_YML="${REPO_ROOT}/rwx-packages/roborev/rwx-package.yml"
PIN="$(sed -n 's/^ *ROBOREV_VERSION: *\([0-9][0-9.]*\).*/\1/p' "${RWX_YML}" | head -1)"
REPACKAGE_VERSION="$(sed -n 's/^version = "\([^"]*\)".*/\1/p' "${WORK}/repackage_section" | head -1)"
PROVISION_VERSION="$(sed -n 's/^roborev\.version *= *"\^\{0,1\}\([^"]*\)".*/\1/p' "${PROVISION_MANIFEST}")"
if [[ -n "${PIN}" && "${PIN}" == "${REPACKAGE_VERSION}" && "${PIN}" == "${PROVISION_VERSION}" ]]; then
  pass "roborev version" "rwx pipeline ${PIN} == repackage ${REPACKAGE_VERSION} == floxhub-provision ^${PROVISION_VERSION}"
else
  fail "roborev version" "drift: rwx-packages/roborev=${PIN:-<missing>}, repackage=${REPACKAGE_VERSION:-<missing>}, floxhub-provision=${PROVISION_VERSION:-<missing>}"
fi

# 4. Paste-safety of the startup script. Its whole purpose includes being
# pasted into Conductor's GUI setup field, which Conductor serializes into
# a TOML multiline string — a triple-double-quote would terminate the
# string early and a backslash line-continuation would join lines with
# leading whitespace stripped. Both are documented constraints in the
# script's header; this turns them into a CI-enforced invariant.
if grep -n '"""' "${STARTUP}" >/dev/null; then
  fail "startup paste-safety" "triple-double-quote sequence present — TOML multiline hazard for the GUI paste"
elif grep -nE '\\$' "${STARTUP}" >/dev/null; then
  fail "startup paste-safety" "backslash line-continuation present — TOML multiline hazard for the GUI paste"
else
  pass "startup paste-safety" "no triple-double-quotes, no backslash line-continuations"
fi

# 5. uv version across the startup script and the two Flox manifests that
# pin it (issue #44). The manifests' uv is a process-scoped activation
# install; the startup script's UV_PIN is the persistent PATH binary —
# different installs of the SAME tool, so version drift between them is
# exactly the confusion the roborev check above exists to prevent.
UV_PIN_V="$(sed -n 's/^UV_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
PREBUILT_UV="$(sed -n 's/^uv\.version *= *"\([^"]*\)".*/\1/p' "${PREBUILT_MANIFEST}")"
PROVISION_UV="$(sed -n 's/^uv\.version *= *"\([^"]*\)".*/\1/p' "${PROVISION_MANIFEST}")"
if [[ -n "${UV_PIN_V}" && "${UV_PIN_V}" == "${PREBUILT_UV}" && "${UV_PIN_V}" == "${PROVISION_UV}" ]]; then
  pass "uv version" "pin ${UV_PIN_V} == prebuilt ${PREBUILT_UV} == floxhub-provision ${PROVISION_UV}"
else
  fail "uv version" "drift: startup-script=${UV_PIN_V:-<missing>}, prebuilt=${PREBUILT_UV:-<missing>}, floxhub-provision=${PROVISION_UV:-<missing>}"
fi

# 6. RESEND_PIN + the per-platform sha256s in resend_install(): exact x.y.z
# pin, and every sha256 in the stage must be 64-char lowercase hex.
RESEND_PIN_VALUE="$(sed -n 's/^RESEND_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if [[ "${RESEND_PIN_VALUE}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pass "RESEND_PIN" "exact pin ${RESEND_PIN_VALUE}"
else
  fail "RESEND_PIN" "missing or not an exact x.y.z pin: ${RESEND_PIN_VALUE:-<missing>}"
fi
awk '/^resend_install\(\)/,/^}$/' "${STARTUP}" | sed -n 's/^ *sha256="\([^"]*\)".*/\1/p' >"${WORK}/resend_hashes"
RESEND_BAD=0
RESEND_N=0
while read -r h; do
  RESEND_N=$((RESEND_N + 1))
  [[ "${h}" =~ ^[0-9a-f]{64}$ ]] || RESEND_BAD=1
done <"${WORK}/resend_hashes"
if [[ ${RESEND_N} -ge 3 && ${RESEND_BAD} -eq 0 ]]; then
  pass "resend sha256" "${RESEND_N} platform hashes, all 64-char hex"
else
  fail "resend sha256" "expected >=3 valid platform hashes, got ${RESEND_N} (bad=${RESEND_BAD})"
fi

# 6b. RAILWAY_PIN + the per-platform sha256s in railway_install(): exact x.y.z
RAILWAY_PIN_VALUE="$(sed -n 's/^RAILWAY_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if [[ "${RAILWAY_PIN_VALUE}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pass "RAILWAY_PIN" "exact pin ${RAILWAY_PIN_VALUE}"
else
  fail "RAILWAY_PIN" "missing or not an exact x.y.z pin: ${RAILWAY_PIN_VALUE:-<missing>}"
fi
awk '/^railway_install\(\)/,/^}$/' "${STARTUP}" | sed -n 's/^ *sha256="\([^"]*\)".*/\1/p' >"${WORK}/railway_hashes"
RAILWAY_BAD=0
RAILWAY_N=0
while IFS= read -r h; do
  RAILWAY_N=$((RAILWAY_N + 1))
  [[ "${h}" =~ ^[0-9a-f]{64}$ ]] || RAILWAY_BAD=1
done <"${WORK}/railway_hashes"
if [[ ${RAILWAY_N} -ge 3 && ${RAILWAY_BAD} -eq 0 ]]; then
  pass "railway sha256" "${RAILWAY_N} platform hashes, all 64-char hex"
else
  fail "railway sha256" "expected >=3 valid platform hashes, got ${RAILWAY_N} (bad=${RAILWAY_BAD})"
fi

# 6d. HOOKDECK_PIN + its per-platform sha256s, and WRANGLER_PIN/SIGGY_PIN (npm, no hashes).
for name in HOOKDECK_PIN WRANGLER_PIN SIGGY_PIN; do
  value="$(sed -n "s/^${name}=\"\([^\"]*\)\".*/\1/p" "${STARTUP}")"
  if [[ "${value}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    pass "${name}" "exact pin ${value}"
  else
    fail "${name}" "missing or not an exact x.y.z pin: ${value:-<missing>}"
  fi
done
HOOKDECK_N="$(awk '/^hookdeck_install\(\)/,/^}$/' "${STARTUP}" | grep -cE '^ *sha256="[0-9a-f]{64}"' || true)"
if [[ "${HOOKDECK_N}" == 4 ]]; then
  pass "hookdeck sha256" "4 platform hashes, all 64-char hex"
else
  fail "hookdeck sha256" "expected 4 valid platform hashes, got ${HOOKDECK_N}"
fi

# 6d2. SENTRY_CLI_PIN + its four per-platform sha256s.
SENTRY_VALUE="$(sed -n 's/^SENTRY_CLI_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if [[ "${SENTRY_VALUE}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pass "SENTRY_CLI_PIN" "exact pin ${SENTRY_VALUE}"
else
  fail "SENTRY_CLI_PIN" "missing or not an exact x.y.z pin: ${SENTRY_VALUE:-<missing>}"
fi
SENTRY_N="$(awk '/^sentry_cli_install\(\)/,/^}$/' "${STARTUP}" | grep -cE '^ *sha256="[0-9a-f]{64}"' || true)"
if [[ "${SENTRY_N}" == 4 ]]; then
  pass "sentry-cli sha256" "4 platform hashes, all 64-char hex"
else
  fail "sentry-cli sha256" "expected 4 valid platform hashes, got ${SENTRY_N}"
fi

# 6e. HOTDATA_PIN + its four per-platform sha256s.
HOTDATA_VALUE="$(sed -n 's/^HOTDATA_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if [[ "${HOTDATA_VALUE}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pass "HOTDATA_PIN" "exact pin ${HOTDATA_VALUE}"
else
  fail "HOTDATA_PIN" "missing or not an exact x.y.z pin: ${HOTDATA_VALUE:-<missing>}"
fi
HOTDATA_N="$(awk '/^hotdata_install\(\)/,/^}$/' "${STARTUP}" | grep -cE '^ *sha256="[0-9a-f]{64}"' || true)"
if [[ "${HOTDATA_N}" == 4 ]]; then
  pass "hotdata sha256" "4 platform hashes, all 64-char hex"
else
  fail "hotdata sha256" "expected 4 valid platform hashes, got ${HOTDATA_N}"
fi

# 6f. GH_PIN + its four per-platform sha256s.
GH_VALUE="$(sed -n 's/^GH_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if [[ "${GH_VALUE}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  pass "GH_PIN" "exact pin ${GH_VALUE}"
else
  fail "GH_PIN" "missing or not an exact x.y.z pin: ${GH_VALUE:-<missing>}"
fi
GH_N="$(awk '/^gh_install\(\)/,/^}$/' "${STARTUP}" | grep -cE '^ *sha256="[0-9a-f]{64}"' || true)"
if [[ "${GH_N}" == 4 ]]; then
  pass "gh sha256" "4 platform hashes, all 64-char hex"
else
  fail "gh sha256" "expected 4 valid platform hashes, got ${GH_N}"
fi

# 6c. OZ_PIN + the per-arch sha256s in oz_install(): the pin is the exact
# oz-stable package version (dotted, ending in .stable.NN) and both Linux
# hashes must be 64-char hex.
OZ_PIN_VALUE="$(sed -n 's/^OZ_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if [[ "${OZ_PIN_VALUE}" =~ ^0\.[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.stable\.[0-9]{2}$ ]]; then
  pass "OZ_PIN" "exact pin ${OZ_PIN_VALUE}"
else
  fail "OZ_PIN" "missing or not an exact oz-stable version: ${OZ_PIN_VALUE:-<missing>}"
fi
awk '/^oz_install\(\)/,/^}$/' "${STARTUP}" | sed -n 's/^ *sha256="\([^"]*\)".*/\1/p' >"${WORK}/oz_hashes"
OZ_BAD=0
OZ_N=0
while IFS= read -r h; do
  OZ_N=$((OZ_N + 1))
  [[ "${h}" =~ ^[0-9a-f]{64}$ ]] || OZ_BAD=1
done <"${WORK}/oz_hashes"
if [[ ${OZ_N} -ge 2 && ${OZ_BAD} -eq 0 ]]; then
  pass "oz sha256" "${OZ_N} platform hashes, all 64-char hex"
else
  fail "oz sha256" "expected >=2 valid platform hashes, got ${OZ_N} (bad=${OZ_BAD})"
fi

# 9. ENTIRE_PIN (issues #91, #290). entire installs the latest release at run
# time; ENTIRE_PIN is only the last-known-good fallback and must be an exact
# x.y.z. The per-platform ENTIRE_SHA256_* constants are gone (checksums come
# from the release's checksums.txt), so they must not reappear.
ENTIRE_PIN_VALUE="$(sed -n 's/^ENTIRE_PIN="\([^"]*\)".*/\1/p' "${STARTUP}")"
if ! [[ "${ENTIRE_PIN_VALUE}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  fail "ENTIRE_PIN" "missing or not an exact x.y.z fallback pin: ${ENTIRE_PIN_VALUE:-<missing>}"
else
  pass "ENTIRE_PIN" "exact fallback pin ${ENTIRE_PIN_VALUE}"
fi
if grep -q '^ENTIRE_SHA256_' "${STARTUP}"; then
  fail "ENTIRE_SHA256_*" "stale hardcoded entire sha256 constants (checksums.txt is used now)"
else
  pass "ENTIRE_SHA256_*" "none (verified against release checksums.txt)"
fi

if [[ ${FAILED} -ne 0 ]]; then
  log "pin validation FAILED"
  exit 1
fi
log "pin validation passed"
