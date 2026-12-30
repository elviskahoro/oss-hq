#!/usr/bin/env bash
# shellcheck disable=SC2312  # $(...) in assignments and rows: stage failures surface through the stages' own || returns and the summary, not by killing the script mid-row
# The single Conductor workspace startup script: the sandbox CLIs agents
# call directly (rwx + auth, infisical, resend, railway, hookdeck, sentry-cli, gh, wrangler, siggy, entire, beacon, uv) plus Python 3.13 and the dnf base tools (jq, ripgrep, git-lfs).
# Code-dev tooling (roborev, pytest, reflex, ruff, pyright, pyrefly, trunk)
# is NOT installed here; it runs as RWX tasks (issue #185, see
# skills/conductor-startup-script).
#
# Two consumers, one file:
#   1. This repo's own workspaces: .conductor/settings.toml runs it. On the
#      AL2023/Vercel sandbox class (dnf, passwordless sudo, user
#      vercel-sandbox) the default python3 is 3.9, hence the python stage.
#   2. Any other repo's workspaces: paste this file's contents into the
#      setup-script field in the Conductor GUI (stored as scripts.setup).
#      Conductor has no API for that field; fixes land in THIS file only and
#      the paste is a hand-refreshed snapshot. Also runs standalone:
#        bash scripts/conductor-startup-script-cloud.sh
#      Repo-agnostic by design: the optional SDK recovery only activates when
#      the locked project references gtm-sdk/cli; no consumer path is assumed.
#
# Also: gtm-linear/gtm-attio (uv pip) after uv.
# Stages: rwx (pinned, checksum-verified) -> infisical -> resend -> railway -> hookdeck -> sentry-cli -> hotdata -> gh (pinned, checksum-verified) -> wrangler (npm) -> siggy (npm) -> entire
# (with git-remote-entire, which git needs on PATH for entire:// remotes) ->
# python3.13 installed ALONGSIDE 3.9 via dnf on AL2023 (SKIP elsewhere) ->
# uv (pinned, checksum-verified) -> oz (pinned oz-stable .deb, unpacked without
# root, checksum-verified; amd64 needs uv for zstd) -> gtm CLIs -> optional gtm-sdk dependency
# recovery -> rwx auth (token validated BEFORE it is persisted, so a bad token
# never overwrites a good one).
#
# Pins: RWX_PIN/INFISICAL_PIN/RESEND_PIN/RAILWAY_PIN/HOOKDECK_PIN/SENTRY_CLI_PIN/HOTDATA_PIN/GH_PIN/WRANGLER_PIN/SIGGY_PIN/ENTIRE_PIN (fallback only)/OZ_PIN/UV_PIN and every sha256
# are the single in-repo home of those constants; scripts/validate-pins.sh
# checks them (uv is also cross-checked against envs/prebuilt and
# envs/floxhub-provision). Bump: new pin + sha256s from the release's
# checksums (hand-hash tarballs where none is published).
#
# Paste-safety (Conductor serializes the GUI field into a TOML multiline
# string): NO triple-double-quote sequences and NO backslash
# line-continuations. No process substitution (sandboxes can lack /dev/fd);
# log to ~/.conductor-setup.log via plain append redirect; idempotent; one
# WORK dir cleaned by an EXIT trap.
#
# Failure posture: always fatal. Every stage records a PASS/WARN/FAIL/SKIP
# row; any FAIL fails the run at the very end, after all stages reported.
#
# Environment: RWX_ACCESS_TOKEN (set in Conductor's environment variables,
# never inline). Without it rwx installs but stays unauthenticated (WARN).
set -euo pipefail

STARTUP_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" ]] && [[ -f "${BASH_SOURCE[0]}" ]]; then
  STARTUP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

# Save the original stdout/stderr as fd 3/4 BEFORE the log redirect: the
# summary and any final error are surfaced there as well, so a failing
# setup is visible wherever its output is presented, not only in the log
# file. Pure fd duplication — no process substitution (the /dev/fd rule).
exec 3>&1 4>&2
# APPEND, never truncate: this repo's .conductor/settings.toml already
# appends everything to this same file, and a standalone/pasted run must
# not wipe an earlier run's log either — each run's "=== setup started ==="
# header keeps the appended log readable run-by-run.
SETUP_LOG="$HOME/.conductor-setup.log"
touch "$SETUP_LOG"
exec >> "$SETUP_LOG" 2>&1
echo "=== setup started $(date -u +%FT%TZ) ==="

# ~/.local/bin is the no-sudo fallback install location; keep it on PATH for
# the rest of setup (later shells normally have it via the profile).
export PATH="${HOME}/.local/bin:${PATH}"

# Leave Git LFS files as pointers so an exhausted LFS budget cannot fail git
# operations during setup. Process-scoped: it does not affect the initial
# workspace clone or later shells. Fetch real files with `git lfs pull`.
export GIT_LFS_SKIP_SMUDGE=1

LOCAL_BIN="/usr/local/bin"
RESULTS=""
FAILED=0
# Tools that had to land in ~/.local/bin because /usr/local/bin was not
# writable and no passwordless sudo existed. They are NOT on the default
# PATH of later setup steps. When the summary finds any, it persists
# ~/.local/bin on PATH in ~/.bashrc and ~/.profile (interactive shells);
# non-interactive harnesses that source neither still export it themselves
# (this repo's settings.toml does).
LOCAL_FALLBACK_TOOLS=""

WORK="$(mktemp -d)"
cleanup() { rm -rf "${WORK}"; }
# EXIT alone does the cleanup. The signal traps exist because a trap that
# only cleans up lets bash RESUME the script with WORK already deleted —
# later stages then fail confusingly — so they exit with the conventional
# codes instead, which re-triggers the EXIT trap (roborev review finding).
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

log() { echo "[startup] $*"; }

# Issue #113 diagnostic: record what setup actually sees at start, so the
# "is the repo cloned / env var set when Conductor runs setup?" question
# gets a real answer from a live run's log.
log "[diag] pwd=$(pwd) conductor_vars=$(env | grep '^CONDUCTOR_' | cut -d= -f1 | tr '\n' ' ')"

record() { # <status> <name> <detail> — one summary row + one log line
  RESULTS="${RESULTS}
 ${2} | ${1} | ${3}"
  log "[${1}] ${2} — ${3}"
}

# persist_local_bin_path: put ~/.local/bin on PATH for later shells by
# appending the export to ~/.bashrc and ~/.profile, once each (mirrors
# entire-auth's ~/.bashrc line). Fails if either file cannot be written.
persist_local_bin_path() {
  # shellcheck disable=SC2016 # literal line for the shell files; expanded by later shells, not here
  local line='export PATH="$HOME/.local/bin:$PATH"'
  local f ok=1
  for f in "${HOME}/.bashrc" "${HOME}/.profile"; do
    grep -qxF "${line}" "${f}" 2>/dev/null || printf '%s\n' "${line}" >> "${f}" || ok=0
  done
  [ "${ok}" -eq 1 ]
}

# note_placement <path>: record tools whose install landed in the
# ~/.local/bin fallback (see LOCAL_FALLBACK_TOOLS above).
note_placement() {
  case "$1" in
  "${HOME}/.local/bin/"*)
    LOCAL_FALLBACK_TOOLS="${LOCAL_FALLBACK_TOOLS} $(basename "$1")"
    ;;
  esac
}

# install_bin <src> <name>: place a file as an executable under
# /usr/local/bin (the convention this repo's setup already uses for
# rwx/infisical) when root or passwordless sudo allows it,
# else under ~/.local/bin. Echoes the installed path on success (nothing on
# failure).
install_bin() {
  local src="$1" name="$2" dir
  if [[ "$(id -u)" == 0 || -w "${LOCAL_BIN}" ]]; then
    install -m 755 "${src}" "${LOCAL_BIN}/${name}" || return 1
    dir="${LOCAL_BIN}"
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    sudo install -m 755 "${src}" "${LOCAL_BIN}/${name}" || return 1
    dir="${LOCAL_BIN}"
  else
    mkdir -p "${HOME}/.local/bin" || return 1
    install -m 755 "${src}" "${HOME}/.local/bin/${name}" || return 1
    dir="${HOME}/.local/bin"
  fi
  printf '%s' "${dir}/${name}"
  echo
}

# checksum_verify <sha256> <file>: works with sha256sum (AL2023) and
# `shasum -a 256` (macOS), which accept the same "<hash>  <file>" stdin form.
checksum_verify() {
  local expected="$1" file="$2"
  local tool="sha256sum"
  if ! command -v sha256sum >/dev/null 2>&1 && command -v shasum >/dev/null 2>&1; then
    tool="shasum -a 256"
  fi
  # shellcheck disable=SC2086  # intentional two-word command (shasum -a 256), not a path to quote
  if ! echo "${expected}  ${file}" | ${tool} -c - >/dev/null; then
    log "error: checksum mismatch for ${file} (expected ${expected})"
    return 1
  fi
}

# --- infisical ----------------------------------------------------------------
# Pinned release binary, fail-closed sha256 (issue #183: fresh cloud
# sandboxes had no `infisical`, so agents fell back to hand-written REST
# calls). Reuse-if-present keeps re-runs cheap and never shadows a host
# install. `infisical init` is deliberately never run. Bump runbook: new pin
# + sha256s from the release's checksums.txt (linux) and checksums-darwin.txt.
INFISICAL_PIN="0.45.10"

infisical_install() {
  if command -v infisical >/dev/null 2>&1; then
    record PASS infisical "reused $(command -v infisical) ($(infisical --version 2>&1 | head -1 || true))"
    return 0
  fi
  local asset sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    asset="cli_${INFISICAL_PIN}_linux_amd64.tar.gz"
    sha256="93feaec51a5a6ff217f6b11aff3c865cb268c46911cc028d751250a032a9ba02"
    ;;
  Linux-aarch64)
    asset="cli_${INFISICAL_PIN}_linux_arm64.tar.gz"
    sha256="c5490f49ecf533c24613b521d714facee0ca345b597f005714af1f1a6997274d"
    ;;
  Darwin-arm64)
    asset="cli_${INFISICAL_PIN}_darwin_arm64.tar.gz"
    sha256="4992c8f717de61b980d3129e8db9d69fd884000c8858834a49d612efee157e2b"
    ;;
  *)
    log "error: no pinned infisical asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local dir="${WORK}/infisical"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/Infisical/cli/releases/download/v${INFISICAL_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  if ! tar -xzf "${dir}/${asset}" -C "${dir}" infisical || [[ ! -x "${dir}/infisical" ]]; then
    log "error: infisical tarball did not yield an executable ./infisical"
    return 1
  fi
  local path
  path="$(install_bin "${dir}/infisical" infisical || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the infisical binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! command -v infisical >/dev/null 2>&1; then
    log "error: infisical installed at ${path} but not on PATH"
    return 1
  fi
  record PASS infisical "v${INFISICAL_PIN} (${path})"
}

# --- rwx --------------------------------------------------------------------
# Pinned static release binary (RWX is not in nixpkgs/Flox; their docs
# recommend pinning for scripted use). Reuse-if-present.
RWX_PIN="v3.41.0"

rwx_install() {
  if command -v rwx >/dev/null 2>&1; then
    record PASS rwx "reused $(command -v rwx) ($(rwx --version 2>&1 | head -1 || true))"
    return 0
  fi
  local os arch sha256 binary path
  os="$(uname -s | tr '[:upper:]' '[:lower:]')"
  arch="$(uname -m | sed s/arm64/aarch64/)"
  case "${os}-${arch}" in
  linux-x86_64) sha256="bf00d54b3cc2b5a533d5d963d391538c8ee4e3102c74f0ffc7cde6f02e418531" ;;
  linux-aarch64) sha256="adee51cde03d3bda22c7cbf150755815c9e343f441c1d54152f31fd0117d7c28" ;;
  darwin-x86_64) sha256="8cb7cbad7b5abb118e8e14acc30668b2951674deb9fc6592329a099b9086bc50" ;;
  darwin-aarch64) sha256="67151ec58c4e4bd662874eba2e4030e8a44cb94538fc03cd69af2f9a618fcdca" ;;
  *)
    log "error: no pinned rwx asset for ${os}-${arch}"
    return 1
    ;;
  esac
  binary="${WORK}/rwx"
  if ! curl -fsSLo "${binary}" "https://github.com/rwx-cloud/rwx/releases/download/${RWX_PIN}/rwx-${os}-${arch}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${binary}"; then
    return 1
  fi
  chmod 755 "${binary}"
  path="$(install_bin "${binary}" rwx || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the rwx binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! rwx --version >/dev/null 2>&1; then
    log "error: installed rwx binary failed its version check"
    return 1
  fi
  record PASS rwx "${RWX_PIN} (${path})"
}

# --- entire (Entire.io CLI) -------------------------------------------------
# Always the latest stable release (issue #290): `entire project agent` and the
# rest of the agents API change quickly, so a stale pin keeps breaking things.
# The latest tag is resolved at install time from the GitHub releases API; the
# tarball comes from install.entire.com (the CLI's own canonical CDN) and is
# verified fail-closed against the checksums.txt published with that release.
# That proves download integrity, not release trustworthiness.
#
# ENTIRE_PIN is only the last-known-good FALLBACK, used when the latest lookup
# fails (offline, GitHub outage, rate limit); the summary row is a WARN that
# says so. There are no per-platform sha256 constants any more.
#
# The tarball ships `entire` and `git-remote-entire` (git's handler for
# `entire://` remotes). An installed entire older than the target version is
# upgraded; a current one is reused.
#
# This stage NEVER auto-runs `entire enable` (a per-repo decision; see
# skills/conductor-startup-script). ENTIRE_NO_AUTO_UPDATE=1 (v0.12.3+) stops
# the CLI self-updating or prompting mid-session.
ENTIRE_PIN="0.14.1"
ENTIRE_RELEASES_API="${ENTIRE_RELEASES_API:-https://api.github.com/repos/entireio/cli/releases/latest}"

# entire_latest_version: print x.y.z of the latest release, or fail.
entire_latest_version() {
  local tag
  tag="$(curl -fsSL --max-time 20 "${ENTIRE_RELEASES_API}" 2>/dev/null |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -1)"
  [[ "${tag}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s' "${tag}"
}

# version_ge <a> <b>: true when a >= b (x.y.z).
version_ge() {
  [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" == "$2" ]]
}

entire_install() {
  export ENTIRE_NO_AUTO_UPDATE=1
  local want fallback=0
  if ! want="$(entire_latest_version)"; then
    want="${ENTIRE_PIN}"
    fallback=1
    log "warn: entire latest-release lookup failed; falling back to pin v${want}"
  fi
  # Reuse requires BOTH binaries and a version >= the target.
  if command -v entire >/dev/null 2>&1 && command -v git-remote-entire >/dev/null 2>&1; then
    local have
    have="$(entire version 2>&1 | sed -n 's/^Entire CLI \([0-9][0-9.]*\).*/\1/p' | head -1)"
    if [[ -n "${have}" ]] && version_ge "${have}" "${want}"; then
      if [[ ${fallback} -eq 1 ]]; then
        record WARN entire "latest lookup failed; reused $(command -v entire) (v${have} >= fallback pin v${want})"
      else
        record PASS entire "reused $(command -v entire) (v${have}, latest)"
      fi
      return 0
    fi
  fi
  local platform asset
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) platform="linux_amd64" ;;
  Linux-aarch64) platform="linux_arm64" ;;
  Darwin-x86_64) platform="darwin_amd64" ;;
  Darwin-arm64) platform="darwin_arm64" ;;
  *)
    log "error: no entire asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  asset="entire_${platform}.tar.gz"
  local base="https://install.entire.com/v${want}"
  local dir="${WORK}/entire"
  mkdir -p "${dir}"
  curl -fsSLo "${dir}/checksums.txt" "${base}/checksums.txt" || return 1
  local sha256
  sha256="$(awk -v a="${asset}" '$2==a {print $1}' "${dir}/checksums.txt" | head -1)"
  if ! [[ "${sha256}" =~ ^[0-9a-f]{64}$ ]]; then
    log "error: no valid sha256 for ${asset} in v${want} checksums.txt"
    return 1
  fi
  curl -fsSLo "${dir}/${asset}" "${base}/${asset}" || return 1
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi

  if ! tar -xzf "${dir}/${asset}" -C "${dir}" ||
    [[ ! -x "${dir}/entire" ]] || [[ ! -x "${dir}/git-remote-entire" ]]; then
    log "error: entire tarball did not yield executable ./entire and ./git-remote-entire"
    return 1
  fi
  local entire_path gre_path
  entire_path="$(install_bin "${dir}/entire" entire || true)"
  gre_path="$(install_bin "${dir}/git-remote-entire" git-remote-entire || true)"
  if [[ -z "${entire_path}" || -z "${gre_path}" ]]; then
    log "error: could not place entire / git-remote-entire in a bin directory (entire=${entire_path:-<none>}, git-remote-entire=${gre_path:-<none>})"
    return 1
  fi
  note_placement "${entire_path}"
  note_placement "${gre_path}"
  hash -r 2>/dev/null || true
  local resolved_entire resolved_gre
  resolved_entire="$(command -v entire 2>/dev/null || true)"
  resolved_gre="$(command -v git-remote-entire 2>/dev/null || true)"
  if [[ -z "${resolved_entire}" || -z "${resolved_gre}" ]]; then
    log "error: entire installed at ${entire_path} but not on PATH (or git-remote-entire missing from PATH)"
    return 1
  fi
  # Both deliverables are placed, but a pre-existing entire earlier on PATH
  # (an operator's manual install in ~/.local/bin — which setup prepends to
  # PATH — is exactly this stage's target machine, issue #91) keeps
  # resolving after the pinned install. Name that state instead of PASSing
  # a pinned-version row over a stale, shadowing binary.
  if [[ "${resolved_entire}" != "${entire_path}" || "${resolved_gre}" != "${gre_path}" ]]; then
    record WARN entire "v${want} installed (entire: ${entire_path}, git-remote-entire: ${gre_path}) but PATH resolves entire to ${resolved_entire} and git-remote-entire to ${resolved_gre} — remove the stale binary or reorder PATH if the new entire must run"
    return 0
  fi
  if [[ ${fallback} -eq 1 ]]; then
    record WARN entire "latest lookup failed; installed fallback pin v${want} (entire: ${entire_path}, git-remote-entire: ${gre_path})"
  else
    record PASS entire "v${want} (latest) (entire: ${entire_path}, git-remote-entire: ${gre_path})"
  fi
}

# --- uv ---------------------------------------------------------------------
# Pinned release binary, fail-closed sha256 (hand-hashed from the release
# tarballs; no checksum file is published). Kept in sync with envs/prebuilt
# and envs/floxhub-provision's uv.version (validate-pins.sh). Tools that used
# to live in a pytools venv (pytest, reflex, ruff, pyright, pyrefly) now run
# as RWX tasks (issue #185).
UV_PIN="0.11.26"

uv_install() {
  if command -v uv >/dev/null 2>&1; then
    if uv --version >/dev/null 2>&1; then
      record PASS uv "reused $(command -v uv) ($(uv --version 2>&1 | head -1 || true))"
      return 0
    fi
    record FAIL uv "uv present at $(command -v uv) but not functional (uv --version failed) — remove it and re-run setup"
    return 1
  fi
  # Asset names are uv-<arch>-<vendor>-<os>.tar.gz (uv's own naming, NOT
  # the os-arch triple rwx uses); each extracts into a directory of
  # the same name containing ./uv.
  local asset sha256 dir path
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    asset="uv-x86_64-unknown-linux-gnu.tar.gz"
    sha256="6426a73c3837e6e2483ee344cbc00f36394d179afcba6183cb77437e67db4af0"
    ;;
  Linux-aarch64)
    asset="uv-aarch64-unknown-linux-gnu.tar.gz"
    sha256="befa1a59c91e96eb601b0fd9a97c03dd666f17baba644b2b4db9c59a767e387e"
    ;;
  Darwin-x86_64)
    asset="uv-x86_64-apple-darwin.tar.gz"
    sha256="922b460202707dd5f4ccacbadbe7f6a546cc46e82a99bf50ca99a7977a78eddd"
    ;;
  Darwin-arm64)
    asset="uv-aarch64-apple-darwin.tar.gz"
    sha256="8f7fbf1708399b921857bce71e1d60f0d3ccf52a30caebc1c1a2f175dce13ab6"
    ;;
  *)
    record FAIL uv "no pinned uv ${UV_PIN} asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  dir="${WORK}/uv"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/astral-sh/uv/releases/download/${UV_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  if ! tar -xzf "${dir}/${asset}" -C "${dir}" || [[ ! -x "${dir}/${asset%.tar.gz}/uv" ]]; then
    log "error: uv tarball did not yield an executable ${asset%.tar.gz}/uv"
    return 1
  fi
  path="$(install_bin "${dir}/${asset%.tar.gz}/uv" uv || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the uv binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  # uvx ships in the same tarball; agents reach for `uvx <tool>` (issues
  # #128/#129), so place it beside uv.
  if [[ -x "${dir}/${asset%.tar.gz}/uvx" ]]; then
    local uvx_path
    uvx_path="$(install_bin "${dir}/${asset%.tar.gz}/uvx" uvx || true)"
    [[ -n "${uvx_path}" ]] && note_placement "${uvx_path}"
  fi
  hash -r 2>/dev/null || true
  if ! uv --version >/dev/null 2>&1; then
    log "error: installed uv binary failed its version check"
    return 1
  fi
  record PASS uv "v${UV_PIN} (${path})"
}

# --- resend -----------------------------------------------------------------
# Pinned release binary, fail-closed sha256 from the release's checksums.txt.
# Reuse-if-present; never shadows a host install. Bump runbook: new pin +
# sha256s from https://github.com/resend/resend-cli/releases checksums.txt.
RESEND_PIN="2.29.0"

resend_install() {
  if command -v resend >/dev/null 2>&1; then
    record PASS resend "reused $(command -v resend) ($(resend --version 2>&1 | head -1 || true))"
    return 0
  fi
  local asset sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    asset="resend-linux-x64.tar.gz"
    sha256="9db20ae279a8ed9200b7a24c39e0491b9c6d878abbf64212546af26fc7423f00"
    ;;
  Linux-aarch64)
    asset="resend-linux-arm64.tar.gz"
    sha256="e743b8e85630b0b189777197787617524c38ab1b8bb3e6be6a49b1d6784759c2"
    ;;
  Darwin-arm64)
    asset="resend-darwin-arm64.tar.gz"
    sha256="cce554fc78eb7bb183efe1d6f46b5658b0a4526f1924208be86a0008314fac59"
    ;;
  Darwin-x86_64)
    asset="resend-darwin-x64.tar.gz"
    sha256="824de5f5349b74171dd16e22ba3b01d74be7dee01be2c4b9d609bfe8adb00bd8"
    ;;
  *)
    log "error: no pinned resend asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local dir="${WORK}/resend"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/resend/resend-cli/releases/download/v${RESEND_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  if ! tar -xzf "${dir}/${asset}" -C "${dir}" resend || [[ ! -x "${dir}/resend" ]]; then
    log "error: resend tarball did not yield an executable ./resend"
    return 1
  fi
  local path
  path="$(install_bin "${dir}/resend" resend || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the resend binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! command -v resend >/dev/null 2>&1; then
    log "error: resend installed at ${path} but not on PATH"
    return 1
  fi
  record PASS resend "v${RESEND_PIN} (${path})"
}

# --- railway ----------------------------------------------------------------
# Pinned release binary (static musl on Linux), fail-closed sha256 from the
# GitHub release asset digests. Reuse-if-present; never shadows a host install.
# Bump runbook: new pin + sha256s from
# `gh release view v<pin> -R railwayapp/cli --json assets`.
RAILWAY_PIN="5.75.0"

railway_install() {
  if command -v railway >/dev/null 2>&1; then
    record PASS railway "reused $(command -v railway) ($(railway --version 2>&1 | head -1 || true))"
    return 0
  fi
  local target sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    target="x86_64-unknown-linux-musl"
    sha256="ba5d9fb5dce1c59789f4216e6b754becd75025ed740388452be55aae83720400"
    ;;
  Linux-aarch64)
    target="aarch64-unknown-linux-musl"
    sha256="963a51fe20772e3fd6006f820842865c7fb901f3a23841f462470913fe23e9b7"
    ;;
  Darwin-arm64)
    target="aarch64-apple-darwin"
    sha256="a56bf201b0963de226a2f93d6445dd75392c530c8dc020c803d737b32a7b9288"
    ;;
  Darwin-x86_64)
    target="x86_64-apple-darwin"
    sha256="701fd07f33eae1df9d22402c33f7a0adbd550fab74e04b3f4b2c999340673f77"
    ;;
  *)
    log "error: no pinned railway asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local asset="railway-v${RAILWAY_PIN}-${target}.tar.gz"
  local dir="${WORK}/railway"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/railwayapp/cli/releases/download/v${RAILWAY_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  if ! tar -xzf "${dir}/${asset}" -C "${dir}" railway || [[ ! -x "${dir}/railway" ]]; then
    log "error: railway tarball did not yield an executable ./railway"
    return 1
  fi
  local path
  path="$(install_bin "${dir}/railway" railway || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the railway binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! command -v railway >/dev/null 2>&1; then
    log "error: railway installed at ${path} but not on PATH"
    return 1
  fi
  record PASS railway "v${RAILWAY_PIN} (${path})"
}

# --- hookdeck ---------------------------------------------------------------
# Pinned release binary, fail-closed sha256 from the GitHub release asset
# digests. Reuse-if-present; never shadows a host install. Bump runbook: new
# pin + sha256s from `gh release view v<pin> -R hookdeck/hookdeck-cli --json assets`.
HOOKDECK_PIN="3.2.0"

hookdeck_install() {
  if command -v hookdeck >/dev/null 2>&1; then
    record PASS hookdeck "reused $(command -v hookdeck) ($(hookdeck version 2>&1 | head -1 || true))"
    return 0
  fi
  local target sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    target="linux_amd64"
    sha256="97baef0b4446e9ef8ba7a8b179f681425656e5059c2b5a86ed067ffdb5f6be78"
    ;;
  Linux-aarch64)
    target="linux_arm64"
    sha256="ce31d4b580fdcb9804041309efc88c1ca94541a642d8e9c3599dee09355f81f2"
    ;;
  Darwin-arm64)
    target="darwin_arm64"
    sha256="0cc4e06cd163b3dd61f2de71ba3706c0befccc9006de7207620fcb6c11c01210"
    ;;
  Darwin-x86_64)
    target="darwin_amd64"
    sha256="421cc248673c5c5e176be10f545b881ddce91bc8e426f95c2c6e1e314a460309"
    ;;
  *)
    log "error: no pinned hookdeck asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local asset="hookdeck_${HOOKDECK_PIN}_${target}.tar.gz"
  local dir="${WORK}/hookdeck"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/hookdeck/hookdeck-cli/releases/download/v${HOOKDECK_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  if ! tar -xzf "${dir}/${asset}" -C "${dir}" hookdeck || [[ ! -x "${dir}/hookdeck" ]]; then
    log "error: hookdeck tarball did not yield an executable ./hookdeck"
    return 1
  fi
  local path
  path="$(install_bin "${dir}/hookdeck" hookdeck || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the hookdeck binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! command -v hookdeck >/dev/null 2>&1; then
    log "error: hookdeck installed at ${path} but not on PATH"
    return 1
  fi
  record PASS hookdeck "v${HOOKDECK_PIN} (${path})"
}

# --- sentry-cli -------------------------------------------------------------
# Pinned release binary (the asset is the bare executable), fail-closed sha256
# from the GitHub release asset digests. Reuse-if-present. Auth is the
# SENTRY_AUTH_TOKEN env var, which sentry-cli reads itself; it is never read,
# written or printed here. Org: pass --org or set SENTRY_ORG=sanhedrin-tech.
# Bump runbook: new pin + sha256s from
# `gh release view <pin> -R getsentry/sentry-cli --json assets` (tag has no "v").
SENTRY_CLI_PIN="3.8.4"

sentry_cli_install() {
  if [[ -z "${SENTRY_AUTH_TOKEN:-}" ]]; then
    record WARN sentry-cli-auth "SENTRY_AUTH_TOKEN not set: sentry-cli will be unauthenticated"
  fi
  if command -v sentry-cli >/dev/null 2>&1; then
    record PASS sentry-cli "reused $(command -v sentry-cli) ($(sentry-cli --version 2>&1 | head -1 || true))"
    return 0
  fi
  local target sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    target="Linux-x86_64"
    sha256="a5adb21837465fad4ac0b12648d2f8b82456cd55f2a80c293f6a342ee8b51374"
    ;;
  Linux-aarch64)
    target="Linux-aarch64"
    sha256="9a0f5ac9a5366e7d96ba96c5bcc9af77d5680f54ebda6cf97cf130947de4e10b"
    ;;
  Darwin-arm64)
    target="Darwin-arm64"
    sha256="fb14923cff95ee5192459e56169b1278bcea575817702b549d3f9c34c25e09f4"
    ;;
  Darwin-x86_64)
    target="Darwin-x86_64"
    sha256="11689b71943f38ea669d53b539a6ce863eff21605e52243deca164893c04ed75"
    ;;
  *)
    log "error: no pinned sentry-cli asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local dir="${WORK}/sentry-cli"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/sentry-cli" "https://github.com/getsentry/sentry-cli/releases/download/${SENTRY_CLI_PIN}/sentry-cli-${target}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/sentry-cli"; then
    return 1
  fi
  chmod +x "${dir}/sentry-cli"
  local path
  path="$(install_bin "${dir}/sentry-cli" sentry-cli || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the sentry-cli binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! command -v sentry-cli >/dev/null 2>&1; then
    log "error: sentry-cli installed at ${path} but not on PATH"
    return 1
  fi
  record PASS sentry-cli "v${SENTRY_CLI_PIN} (${path})"
}

# --- hotdata ----------------------------------------------------------------
# Pinned release tarball (the cargo-dist asset the official installer fetches,
# https://hotdata.dev/install; docs https://www.hotdata.dev/docs/cli-reference),
# fail-closed sha256 from `gh release view v<pin> -R hotdata-dev/hotdata-cli
# --json assets`. Installs only the binary: no brew, no skill install, no
# login. Auth stays separate (HOTDATA_API_KEY from the environment).
HOTDATA_PIN="0.49.0"

hotdata_install() {
  if command -v hotdata >/dev/null 2>&1; then
    record PASS hotdata "reused $(command -v hotdata) ($(hotdata --version 2>&1 | head -1 || true))"
    return 0
  fi
  local target sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    target="x86_64-unknown-linux-gnu"
    sha256="174180ed1539c76127ffaca00bdb0bf7d068af8b8d13ce41f9d47ceb9336dc02"
    ;;
  Linux-aarch64)
    target="aarch64-unknown-linux-gnu"
    sha256="b0761487c0ef20744afed59d5fce10a41a02fcdc2f92634590ca14b3631df37a"
    ;;
  Darwin-arm64)
    target="aarch64-apple-darwin"
    sha256="9fb79430e687e883dcd9849b8602267bcdd91ac29e31c6218f10e500c0e0ba8f"
    ;;
  Darwin-x86_64)
    target="x86_64-apple-darwin"
    sha256="28c143e9594fc05cd02df0c1feeeaef7bdb64538b1426d889e82993c1703e6b0"
    ;;
  *)
    log "error: no pinned hotdata asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local asset="hotdata-cli-${target}.tar.xz"
  local dir="${WORK}/hotdata"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/hotdata-dev/hotdata-cli/releases/download/v${HOTDATA_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  if ! tar -xJf "${dir}/${asset}" -C "${dir}" --strip-components=1 "hotdata-cli-${target}/hotdata" || [[ ! -x "${dir}/hotdata" ]]; then
    log "error: hotdata tarball did not yield an executable hotdata"
    return 1
  fi
  local path
  path="$(install_bin "${dir}/hotdata" hotdata || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the hotdata binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! command -v hotdata >/dev/null 2>&1; then
    log "error: hotdata installed at ${path} but not on PATH"
    return 1
  fi
  if ! hotdata --version >/dev/null 2>&1; then
    log "error: hotdata installed at ${path} but --version failed"
    return 1
  fi
  record PASS hotdata "v${HOTDATA_PIN} (${path})"
}

# --- gh (GitHub CLI) ----------------------------------------------------------
# Pinned release archive (tar.gz on Linux, zip on macOS), fail-closed sha256
# from `gh release view v<pin> -R cli/cli --json assets`. Reuse-if-present.
# Auth is the GH_TOKEN env var, which gh reads itself; it is never read,
# written or printed here (gh-auth stage below only validates it).
GH_PIN="2.108.0"

gh_install() {
  if command -v gh >/dev/null 2>&1; then
    record PASS gh "reused $(command -v gh) ($(gh --version 2>&1 | head -1 || true))"
    return 0
  fi
  local asset sha256 is_zip=0
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    asset="gh_${GH_PIN}_linux_amd64.tar.gz"
    sha256="09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e"
    ;;
  Linux-aarch64)
    asset="gh_${GH_PIN}_linux_arm64.tar.gz"
    sha256="46bb1b078dc84ce817b6a14dc1eeb3e1d7c7e6c16f61a84b73ed8a2f4466df02"
    ;;
  Darwin-arm64)
    asset="gh_${GH_PIN}_macOS_arm64.zip"
    sha256="1d64e18a3b08c9c22109179b4c7e71efee59851afdcf36a67f0dbedbb77dc509"
    is_zip=1
    ;;
  Darwin-x86_64)
    asset="gh_${GH_PIN}_macOS_amd64.zip"
    sha256="6cbee34b495083414c5d24539741b1cd0628ac96f8ee1007ca205f1a4a3f50c4"
    is_zip=1
    ;;
  *)
    log "error: no pinned gh asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  local dir="${WORK}/gh"
  mkdir -p "${dir}"
  if ! curl -fsSLo "${dir}/${asset}" "https://github.com/cli/cli/releases/download/v${GH_PIN}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  local src="${dir}/${asset%.tar.gz}/bin/gh"
  if [[ ${is_zip} == 1 ]]; then
    src="${dir}/${asset%.zip}/bin/gh"
    if ! command -v unzip >/dev/null 2>&1; then
      log "error: unzip is required to unpack the macOS gh archive"
      return 1
    fi
    if ! unzip -q -o "${dir}/${asset}" -d "${dir}" || [[ ! -x "${src}" ]]; then
      log "error: gh archive did not yield an executable ${asset%.zip}/bin/gh"
      return 1
    fi
  elif ! tar -xzf "${dir}/${asset}" -C "${dir}" || [[ ! -x "${src}" ]]; then
    log "error: gh tarball did not yield an executable ${asset%.tar.gz}/bin/gh"
    return 1
  fi
  local path
  path="$(install_bin "${src}" gh || true)"
  if [[ -z "${path}" ]]; then
    log "error: could not place the gh binary in a bin directory"
    return 1
  fi
  note_placement "${path}"
  hash -r 2>/dev/null || true
  if ! gh --version >/dev/null 2>&1; then
    log "error: installed gh binary failed its version check"
    return 1
  fi
  record PASS gh "v${GH_PIN} (${path})"
}

# Validate GH_TOKEN/GITHUB_TOKEN via gh itself; never print the token. A
# missing or rejected token is a WARN (gh still works unauthenticated for
# public reads), matching the sentry-cli posture.
gh_auth() {
  if ! command -v gh >/dev/null 2>&1; then
    record SKIP gh-auth "gh not installed — skipping auth (see the gh install row above)"
    return 0
  fi
  if [[ -n "${GH_TOKEN:-}" || -n "${GITHUB_TOKEN:-}" ]]; then
    if gh auth status >/dev/null 2>&1; then
      record PASS gh-auth "GH_TOKEN validated (gh auth status)"
    else
      record WARN gh-auth "GH_TOKEN/GITHUB_TOKEN rejected — gh auth status failed (expired or wrong scope?)"
    fi
  elif gh auth status >/dev/null 2>&1; then
    record PASS gh-auth "no GH_TOKEN, but an existing gh login validated (gh auth status)"
  else
    record WARN gh-auth "GH_TOKEN not set — gh installed but unauthenticated; set GH_TOKEN in Conductor environment variables"
  fi
  return 0
}

# --- wrangler (Cloudflare CLI) ----------------------------------------------
# Exact-version npm install (npm checks the registry integrity hash). Needs an
# existing Node >= 22.12 and npm; without them the stage WARNs, since this
# script does not provision Node. Bump runbook: `npm view wrangler version`.
WRANGLER_PIN="4.170.0"

wrangler_install() {
  if command -v wrangler >/dev/null 2>&1; then
    record PASS wrangler "reused $(command -v wrangler) ($(wrangler --version 2>&1 | head -1 || true))"
    return 0
  fi
  if ! command -v npm >/dev/null 2>&1 || ! node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 12) ? 0 : 1)' 2>/dev/null; then
    record WARN wrangler "not installed: needs npm and Node >= 22.12"
    return 0
  fi
  local sudo_cmd prefix="/usr/local"
  if ! sudo_cmd="$(priv_cmd)"; then
    sudo_cmd=""
    prefix="${HOME}/.local"
  fi
  if ! ${sudo_cmd} env "PATH=${PATH}" npm install --global --prefix "${prefix}" "wrangler@${WRANGLER_PIN}"; then
    log "error: npm install wrangler@${WRANGLER_PIN} failed"
    return 1
  fi
  note_placement "${prefix}/bin/wrangler"
  hash -r 2>/dev/null || true
  if ! wrangler --version >/dev/null 2>&1; then
    log "error: installed wrangler failed its version check"
    return 1
  fi
  record PASS wrangler "v${WRANGLER_PIN} (${prefix}/bin/wrangler)"
}

# --- siggy (Statsig CLI) ------------------------------------------------------
# Exact-version npm install (@statsig/siggy). Needs npm and Node >= 22.12 like
# wrangler; without them the stage WARNs. Bump runbook: `npm view @statsig/siggy version`.
SIGGY_PIN="0.0.4"

siggy_install() {
  if command -v siggy >/dev/null 2>&1; then
    record PASS siggy "reused $(command -v siggy)"
    return 0
  fi
  if ! command -v npm >/dev/null 2>&1 || ! node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 12) ? 0 : 1)' 2>/dev/null; then
    record WARN siggy "not installed: needs npm and Node >= 22.12"
    return 0
  fi
  local sudo_cmd prefix="/usr/local"
  if ! sudo_cmd="$(priv_cmd)"; then
    sudo_cmd=""
    prefix="${HOME}/.local"
  fi
  if ! ${sudo_cmd} env "PATH=${PATH}" npm install --global --prefix "${prefix}" "@statsig/siggy@${SIGGY_PIN}"; then
    log "error: npm install @statsig/siggy@${SIGGY_PIN} failed"
    return 1
  fi
  note_placement "${prefix}/bin/siggy"
  hash -r 2>/dev/null || true
  if ! siggy --help >/dev/null 2>&1; then
    log "error: installed siggy failed its help check"
    return 1
  fi
  record PASS siggy "v${SIGGY_PIN} (${prefix}/bin/siggy)"
}

# --- oz (Warp's agent CLI) ----------------------------------------------------
# Pinned oz-stable .deb from releases.warp.dev (the versioned pool behind
# Warp's apt repo; its Packages index publishes the sha256s below), fail-closed
# sha256. A .deb is only an ar archive wrapping data.tar.xz, so python3 unpacks
# it without root, dpkg, or ar: the tree lands in /opt/warpdotdev (root or
# passwordless sudo) or ~/.local/opt/warpdotdev, with an oz symlink in the bin
# dir. The binary finds resources/ beside itself, so the symlink targets the
# real file and the tree stays together. Warp publishes no pinned macOS asset
# (brew install --cask oz), so Darwin SKIPs. Bump runbook: new pin + the
# amd64/arm64 sha256s from
# https://releases.warp.dev/linux/deb/dists/stable/main/binary-<arch>/Packages.
OZ_PIN="0.2026.11.18.08.17.stable.04"

oz_install() {
  if command -v oz >/dev/null 2>&1; then
    record PASS oz "reused $(command -v oz) ($(oz --version 2>&1 | head -1 || true))"
    return 0
  fi
  local arch sha256
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    arch="amd64"
    sha256="fb02503e3e1f55213dfb11dcb12e5cddacf424f5af1383032ab6267f8c830060"
    ;;
  Linux-aarch64)
    arch="arm64"
    sha256="0498651bcd69b993b577156db472c969ac2b47b07d6d822f8666f116c88b0a1d"
    ;;
  Darwin-*)
    record SKIP oz "no pinned Oz asset for macOS; install with: brew install --cask oz"
    return 0
    ;;
  *)
    log "error: no pinned oz asset for $(uname -s)-$(uname -m)"
    return 1
    ;;
  esac
  if ! command -v python3 >/dev/null 2>&1; then
    log "error: python3 is required to unpack the oz .deb"
    return 1
  fi
  local tag="v${OZ_PIN%.*}_${OZ_PIN##*.}"
  local asset="oz-stable_${OZ_PIN}_${arch}.deb"
  local dir="${WORK}/oz"
  mkdir -p "${dir}/root"
  if ! curl -fsSLo "${dir}/${asset}" "https://releases.warp.dev/stable/${tag}/${asset}"; then
    return 1
  fi
  if ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    return 1
  fi
  cat >"${dir}/unpack.py" <<'OZ_UNPACK'
import io
import sys
import tarfile

deb, dest = sys.argv[1], sys.argv[2]
with open(deb, "rb") as fh:
    data = fh.read()
if data[:8] != b"!<arch>\n":
    sys.exit("not an ar archive")
pos = 8
name = payload = None
while pos + 60 <= len(data):
    member = data[pos : pos + 16].decode().strip().rstrip("/")
    size = int(data[pos + 48 : pos + 58].decode().strip())
    if member.startswith("data.tar"):
        name, payload = member, data[pos + 60 : pos + 60 + size]
        break
    pos += 60 + size + (size & 1)
if payload is None:
    sys.exit("no data.tar member in the deb")
if name.endswith(".zst"):
    try:
        from compression import zstd

        raw = zstd.ZstdDecompressor().decompress(payload)
    except ImportError:
        try:
            import zstandard
        except ImportError:
            sys.exit(3)
        raw = zstandard.ZstdDecompressor().stream_reader(io.BytesIO(payload)).read()
    payload = raw
prefix = "./opt/warpdotdev/oz-stable/"
with tarfile.open(fileobj=io.BytesIO(payload)) as tar:
    members = [m for m in tar.getmembers() if m.name.startswith(prefix)]
    tar.extractall(dest, members=members)
OZ_UNPACK
  # amd64 debs carry a zstd data member, which python lacks before 3.14 and
  # neither AL2023 nor Ubuntu ship a zstd CLI by default: python exits 3 and
  # the unpack reruns under uv with a pinned zstandard wheel (checksum-
  # verified .deb only; the wheel just decompresses it).
  local unpack_rc=0
  python3 "${dir}/unpack.py" "${dir}/${asset}" "${dir}/root" || unpack_rc=$?
  if [[ ${unpack_rc} == 3 ]]; then
    if ! command -v uv >/dev/null 2>&1; then
      log "error: the oz .deb is zstd-compressed and uv is unavailable to supply a decompressor"
      return 1
    fi
    unpack_rc=0
    uv run --no-project --with zstandard==0.23.0 python "${dir}/unpack.py" "${dir}/${asset}" "${dir}/root" || unpack_rc=$?
  fi
  if [[ ${unpack_rc} != 0 ]]; then
    log "error: could not unpack the oz .deb"
    return 1
  fi
  local tree="${dir}/root/opt/warpdotdev/oz-stable"
  if [[ ! -x "${tree}/oz" ]]; then
    log "error: oz .deb did not yield an executable opt/warpdotdev/oz-stable/oz"
    return 1
  fi
  local sudo_cmd root link
  if sudo_cmd="$(priv_cmd)"; then
    root="/opt/warpdotdev"
    link="${LOCAL_BIN}/oz"
  else
    sudo_cmd=""
    root="${HOME}/.local/opt/warpdotdev"
    link="${HOME}/.local/bin/oz"
  fi
  if ! ${sudo_cmd} mkdir -p "${root}" "$(dirname "${link}")" ||
    ! ${sudo_cmd} rm -rf "${root}/oz-stable" ||
    ! ${sudo_cmd} cp -a "${tree}" "${root}/oz-stable" ||
    ! ${sudo_cmd} ln -sfn "${root}/oz-stable/oz" "${link}"; then
    log "error: could not place oz under ${root}"
    return 1
  fi
  note_placement "${link}"
  hash -r 2>/dev/null || true
  local out
  if ! out="$(oz --version 2>&1)"; then
    log "error: installed oz failed its version check: ${out}"
    return 1
  fi
  record PASS oz "${out%%$'\n'*} (${link} -> ${root}/oz-stable/oz)"
}

# --- python3.13 -------------------------------------------------------------
# Installed ALONGSIDE the AL2023 default 3.9, never as a replacement: dnf's
# shebang is the absolute #!/usr/bin/python3, so a /usr/local/bin/python3
# symlink shadows PATH lookups only (asserted by the container test suite).
python313_ok() { python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 13) else 1)' 2>/dev/null; }

python313_stage() {
  if python313_ok; then
    record PASS python3.13 "already $(python3 --version 2>&1 | head -1 || true) ($(command -v python3))"
    return 0
  fi
  if [[ "$(uname -s)" != "Linux" ]] || ! command -v dnf >/dev/null 2>&1; then
    record SKIP python3.13 "not the AL2023 target class (no dnf on $(uname -s)); cannot install here, continuing"
    return 0
  fi
  local sudo_cmd=""
  if [[ "$(id -u)" != 0 ]]; then
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo_cmd="sudo"
    else
      record SKIP python3.13 "no root or passwordless sudo; cannot dnf-install here, continuing"
      return 0
    fi
  fi
  log "installing python3.13 (AL2023 default python3 is 3.9)"
  if ! ${sudo_cmd} dnf install -y python3.13; then
    log "error: dnf install python3.13 failed"
    return 1
  fi
  local pip_ok=0
  if ${sudo_cmd} dnf install -y python3.13-pip; then
    pip_ok=1
  elif ${sudo_cmd} /usr/bin/python3.13 -m ensurepip --upgrade >/dev/null 2>&1; then
    pip_ok=1
  fi
  if [[ ! -x /usr/bin/python3.13 ]]; then
    log "error: dnf reports success but /usr/bin/python3.13 is missing"
    return 1
  fi
  ${sudo_cmd} ln -sfn /usr/bin/python3.13 "${LOCAL_BIN}/python3"
  if [[ ${pip_ok} == 1 && -e /usr/bin/pip3.13 ]]; then
    ${sudo_cmd} ln -sfn /usr/bin/pip3.13 "${LOCAL_BIN}/pip3"
  fi
  hash -r 2>/dev/null || true
  if ! python313_ok; then
    log "error: python3 still not >=3.13 after install (resolved: $(command -v python3 || true), $(python3 --version 2>&1 | head -1 || true))"
    return 1
  fi
  local detail
  detail="$(python3 --version 2>&1 | head -1 || true) via $(command -v python3)"
  if [[ ${pip_ok} != 1 ]]; then
    detail="${detail} (pip unavailable: no python3.13-pip package and ensurepip failed)"
  fi
  record PASS python3.13 "${detail}"
}

# --- rwx authentication -----------------------------------------------------
# Validate FIRST via the env var (rwx reads RWX_ACCESS_TOKEN on its own),
# persist ONLY on success — a bad token must never overwrite a valid token
# left by a previous `rwx login`. The persisted file is byte-identical to
# what `rwx login` writes, so later shells work without the env var; it is
# created 600 from the start (umask inside a subshell) rather than chmod'd
# after the fact. A pre-existing token file is validated and reported
# instead of ignored; and the stage skips cleanly when rwx failed to
# install, rather than recording a misleading "token rejected" row.
rwx_auth() {
  if ! command -v rwx >/dev/null 2>&1; then
    record SKIP rwx-auth "rwx not installed — skipping auth (see the rwx install row above)"
    return 0
  fi
  # No plain token? Pick RWX_ACCESS_TOKEN_<OWNER> (or RWC_) for the repo owner
  # parsed from origin; the sandbox injects only the suffixed names.
  if [[ -z "${RWX_ACCESS_TOKEN:-}" ]]; then
    local owner_url owner owner_token
    owner_url="$(git remote get-url origin 2>/dev/null || true)"
    owner="$(printf '%s' "${owner_url}" | sed -E 's#.*[:/]([^/]+)/[^/]+$#\1#' | tr 'a-z-' 'A-Z_')"
    if [[ -n "${owner}" ]]; then
      owner_token="$(printenv "RWX_ACCESS_TOKEN_${owner}" || printenv "RWC_ACCESS_TOKEN_${owner}" || true)"
      if [[ -n "${owner_token}" ]]; then
        export RWX_ACCESS_TOKEN="${owner_token}"
      fi
    fi
  fi
  if [[ -n "${RWX_ACCESS_TOKEN:-}" ]]; then
    if rwx whoami; then
      mkdir -p "${HOME}/.config/rwx"
      # Atomic persist: write a temp file in the same directory, then mv -f
      # (rename) into place. A truncate-then-write redirect could destroy a
      # previously valid token when the write itself fails mid-way
      # (ENOSPC/EIO); a failed rename leaves the old file intact. The temp
      # file is created 600 via the umask subshell and mv carries those
      # perms to the final name; rm -f on the failure path so a broken
      # persist leaves nothing behind.
      local token_tmp="${HOME}/.config/rwx/accesstoken.tmp"
      if (umask 077; printf '%s' "${RWX_ACCESS_TOKEN}" > "${token_tmp}") &&
        mv -f "${token_tmp}" "${HOME}/.config/rwx/accesstoken"; then
        record PASS rwx-auth "token validated (rwx whoami) and persisted to ~/.config/rwx/accesstoken"
      else
        rm -f "${token_tmp}"
        record FAIL rwx-auth "token validated but persisting to ~/.config/rwx/accesstoken failed; any previously persisted token was left untouched"
        return 1
      fi
    else
      record FAIL rwx-auth "RWX_ACCESS_TOKEN rejected — rwx whoami failed (expired or wrong token?); any previously persisted token was left untouched"
      return 1
    fi
  elif [[ -s "${HOME}/.config/rwx/accesstoken" ]]; then
    if rwx whoami; then
      record PASS rwx-auth "no RWX_ACCESS_TOKEN, but the existing ~/.config/rwx/accesstoken validated (rwx whoami)"
    else
      record WARN rwx-auth "existing ~/.config/rwx/accesstoken rejected — run rwx login, or set RWX_ACCESS_TOKEN in Conductor environment variables"
    fi
  else
    record WARN rwx-auth "RWX_ACCESS_TOKEN not set — rwx installed but unauthenticated; set it in Conductor environment variables and re-run setup, or run rwx login in a workspace terminal"
  fi
  return 0
}

# --- entire auth ----------------------------------------------------------------
# Sandboxes have no OS keyring, so use the file token store. The sandbox injects
# only ENTIRE_TOKEN_<OWNER>; map the repo owner's one to ENTIRE_TOKEN. Persist
# both for later shells in a 0600 file sourced from ~/.bashrc. Never printed.
entire_auth() {
  if ! command -v entire >/dev/null 2>&1; then
    record SKIP entire-auth "entire not installed"
    return 0
  fi
  export ENTIRE_TOKEN_STORE=file
  if [[ -z "${ENTIRE_TOKEN:-}" ]]; then
    local owner_url owner owner_token
    owner_url="$(git remote get-url origin 2>/dev/null || true)"
    owner="$(printf '%s' "${owner_url}" | sed -E 's#.*[:/]([^/]+)/[^/]+$#\1#' | tr 'a-z-' 'A-Z_')"
    if [[ -n "${owner}" ]]; then
      owner_token="$(printenv "ENTIRE_TOKEN_${owner}" || true)"
      if [[ -n "${owner_token}" ]]; then
        export ENTIRE_TOKEN="${owner_token}"
      fi
    fi
  fi
  if [[ -z "${ENTIRE_TOKEN:-}" ]]; then
    if entire auth status >/dev/null 2>&1; then
      record PASS entire-auth "no ENTIRE_TOKEN, but an existing file-store login validated"
    else
      record WARN entire-auth "ENTIRE_TOKEN not set — set ENTIRE_TOKEN_<OWNER> in Conductor environment variables, or see skills/entire-device-login"
    fi
    return 0
  fi
  if ! entire auth status >/dev/null 2>&1; then
    record WARN entire-auth "ENTIRE_TOKEN rejected — entire auth status failed (expired? tokens last 8h)"
    return 0
  fi
  local envfile="${HOME}/.config/entire/env" tmp
  mkdir -p "${HOME}/.config/entire"
  tmp="$(mktemp "${envfile}.XXXXXX")"
  if (umask 077; printf 'export ENTIRE_TOKEN_STORE=file\nexport ENTIRE_TOKEN=%s\n' "${ENTIRE_TOKEN}" > "${tmp}") &&
    mv -f "${tmp}" "${envfile}"; then
    # shellcheck disable=SC2016 # expanded by the login shell, not here
    local line='[ -f "$HOME/.config/entire/env" ] && . "$HOME/.config/entire/env"'
    grep -qxF "${line}" "${HOME}/.bashrc" 2>/dev/null || printf '%s\n' "${line}" >> "${HOME}/.bashrc"
    record PASS entire-auth "ENTIRE_TOKEN validated; persisted to ${envfile} (sourced from ~/.bashrc)"
  else
    rm -f "${tmp}"
    record WARN entire-auth "ENTIRE_TOKEN valid but could not be persisted"
  fi
  return 0
}

# --- beacon (Asymptote Beacon: local agent session capture) ---------------------
# Latest release from the GitHub API; the linux tarball is verified fail-closed
# against that release's checksums.txt (download integrity only). Local-only:
# `beacon endpoint install` keeps the default local destination. This stage never
# runs `beacon login`, `endpoint connect` (browser sign-in, uploads transcripts)
# or `skills install`. Every failure here is a WARN: telemetry is optional.
# BEACON_PIN is only the fallback when the latest lookup fails.
BEACON_PIN="1.4.7"
BEACON_RELEASES_API="${BEACON_RELEASES_API:-https://api.github.com/repos/asymptote-labs/agent-beacon/releases/latest}"

beacon_latest_version() {
  local tag
  tag="$(curl -fsSL --max-time 20 "${BEACON_RELEASES_API}" 2>/dev/null |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -1)"
  [[ "${tag}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s' "${tag}"
}

beacon_install() {
  local want fallback=0 platform
  case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) platform="linux_amd64" ;;
  Linux-aarch64) platform="linux_arm64" ;;
  *)
    record SKIP beacon "no linux tarball for $(uname -s)-$(uname -m) (macOS: brew install beacon)"
    return 0
    ;;
  esac
  if ! want="$(beacon_latest_version)"; then
    want="${BEACON_PIN}"
    fallback=1
    log "warn: beacon latest-release lookup failed; falling back to pin v${want}"
  fi
  if command -v beacon >/dev/null 2>&1; then
    local have
    have="$(timeout 10 beacon version </dev/null 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)"
    if [[ -n "${have}" ]] && version_ge "${have}" "${want}"; then
      record PASS beacon "reused $(command -v beacon) (v${have})"
      return 0
    fi
  fi
  local asset="beacon_${want}_${platform}.tar.gz"
  local base="https://github.com/asymptote-labs/agent-beacon/releases/download/v${want}"
  local dir="${WORK}/beacon" sha256 b
  mkdir -p "${dir}"
  if ! curl -fsSL --max-time 60 -o "${dir}/checksums.txt" "${base}/checksums.txt"; then
    record WARN beacon "could not download checksums.txt for v${want}; not installed"
    return 0
  fi
  sha256="$(awk -v a="${asset}" '$2==a {print $1}' "${dir}/checksums.txt" | head -1)"
  if ! [[ "${sha256}" =~ ^[0-9a-f]{64}$ ]]; then
    record WARN beacon "no valid sha256 for ${asset}; not installed"
    return 0
  fi
  if ! curl -fsSL --max-time 120 -o "${dir}/${asset}" "${base}/${asset}" || ! checksum_verify "${sha256}" "${dir}/${asset}"; then
    record WARN beacon "download or checksum failed for ${asset}; not installed"
    return 0
  fi
  if ! tar -xzf "${dir}/${asset}" -C "${dir}" || [[ ! -x "${dir}/beacon" ]]; then
    record WARN beacon "tarball did not yield an executable beacon; not installed"
    return 0
  fi
  local placed
  for b in beacon beacon-vector beacon-otelcol beacon-hooks; do
    [[ -x "${dir}/${b}" ]] || continue
    placed="$(install_bin "${dir}/${b}" "${b}" || true)"
    if [[ -z "${placed}" ]]; then
      record WARN beacon "could not place ${b} in a bin directory"
      return 0
    fi
    note_placement "${placed}"
  done
  hash -r 2>/dev/null || true
  if ! command -v beacon >/dev/null 2>&1; then
    record WARN beacon "installed but not on PATH"
    return 0
  fi
  if [[ ${fallback} -eq 1 ]]; then
    record WARN beacon "latest lookup failed; installed fallback pin v${want}"
  else
    record PASS beacon "v${want} (latest) ($(command -v beacon))"
  fi
}

# beacon_check_dataset: Axiom OTel datasets are typed per signal, and a missing one
# 404s every export silently. WARN when the X-Axiom-Dataset named in
# BEACON_OTLP_HEADERS does not exist (test POST of an empty OTLP log; the token
# goes through a 0600 curl config, never argv or output). Only for api.axiom.co.
beacon_check_dataset() {
  [[ "${BEACON_OTLP_ENDPOINT:-}" == https://api.axiom.co* && -n "${BEACON_OTLP_HEADERS:-}" ]] || return 0
  local ds auth cfg code
  ds="$(printf '%s\n' "${BEACON_OTLP_HEADERS}" | sed -n 's/^X-Axiom-Dataset=//p' | head -1)"
  auth="$(printf '%s\n' "${BEACON_OTLP_HEADERS}" | sed -n 's/^Authorization=//p' | head -1)"
  if [[ -z "${ds}" || -z "${auth}" ]]; then
    local miss=""
    [[ -z "${auth}" ]] && miss="Authorization="
    [[ -z "${ds}" ]] && miss="${miss:+${miss} or }X-Axiom-Dataset="
    record WARN beacon-setup "BEACON_OTLP_HEADERS has no ${miss} line (newline-separated name=value); Axiom export will 401"
    return 0
  fi
  cfg="${WORK}/beacon-axiom-check"
  (umask 077 && printf 'header = "Authorization: %s"\nheader = "X-Axiom-Dataset: %s"\nheader = "Content-Type: application/json"\n' "${auth}" "${ds}" >"${cfg}")
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 -K "${cfg}" -d '{"resourceLogs":[]}' "${BEACON_OTLP_ENDPOINT%/}/v1/logs" 2>/dev/null)"
  rm -f "${cfg}"
  if [[ "${code}" == 404 ]]; then
    record WARN beacon-setup "Axiom dataset '${ds}' does not exist (404); use a logs dataset, e.g. beacon-logs"
  fi
  return 0
}

# beacon_service_mode: Conductor sandboxes run sandbox-init as PID 1 with systemd
# offline, so the collector must use Beacon's supervised backend (--service none).
beacon_service_mode() {
  if [[ -r /proc/1/comm ]] && grep -qx systemd /proc/1/comm 2>/dev/null; then
    printf '%s' auto
  else
    printf '%s' none
  fi
}

# beacon_otlp_forward_args: when BEACON_OTLP_ENDPOINT is set, append forward flags to
# the array name passed as $1 and set $2 (nameref int) to 1. Headers use a 0600 file.
beacon_otlp_forward_args() {
  local -n _out_args=$1
  local -n _out_fwd=$2
  _out_fwd=0
  [[ -n "${BEACON_OTLP_ENDPOINT:-}" ]] || return 0
  _out_fwd=1
  _out_args+=(--otlp-forward-endpoint "${BEACON_OTLP_ENDPOINT}" --otlp-forward-protocol "${BEACON_OTLP_PROTOCOL:-grpc}")
  if [[ -n "${BEACON_OTLP_HEADERS:-}" ]]; then
    local hdr="${WORK}/beacon-otlp-headers"
    (umask 077 && printf '%s\n' "${BEACON_OTLP_HEADERS}" >"${hdr}")
    _out_args+=(--otlp-forward-headers-file "${hdr}")
  fi
}

# beacon_collector_watchdog_ensure: supervised collectors are not restarted by the OS.
# A detached loop repairs when doctor fails (covers resume after the VM sleeps).
beacon_collector_watchdog_ensure() {
  [[ "$(beacon_service_mode)" == none ]] || return 0
  local dir="${HOME}/.beacon/endpoint" wd="${HOME}/.beacon/endpoint/collector-watchdog.sh"
  local pidf="${dir}/collector-watchdog.pid" log="${dir}/collector-watchdog.out"
  mkdir -p "${dir}"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    printf '%s\n' 'set -u'
    # shellcheck disable=SC2016 # literal lines for collector-watchdog.sh; ${HOME} expands here, the rest at watchdog runtime
    printf '%s\n' 'export PATH="'"${HOME}"'/.local/bin:/usr/local/bin:${PATH}"'
    # shellcheck disable=SC2016
    printf '%s\n' 'INTERVAL="${BEACON_COLLECTOR_WATCHDOG_INTERVAL:-60}"'
    printf '%s\n' 'while true; do'
    printf '%s\n' '  if command -v beacon >/dev/null 2>&1; then'
    printf '%s\n' '    if ! timeout 30 beacon endpoint doctor --user </dev/null >/dev/null 2>&1; then'
    printf '%s\n' '      timeout 60 setsid beacon endpoint repair --user --service none </dev/null >/dev/null 2>&1 || true'
    printf '%s\n' '    fi'
    printf '%s\n' '  fi'
    # shellcheck disable=SC2016
    printf '%s\n' '  sleep "${INTERVAL}"'
    printf '%s\n' 'done'
  } >"${wd}"
  chmod 0700 "${wd}"
  if [[ -f "${pidf}" ]]; then
    local oldpid
    oldpid="$(tr -dc '0-9' <"${pidf}" 2>/dev/null || true)"
    if [[ -n "${oldpid}" ]] && kill -0 "${oldpid}" 2>/dev/null; then
      return 0
    fi
  fi
  if command -v setsid >/dev/null 2>&1; then
    setsid bash "${wd}" </dev/null >>"${log}" 2>&1 &
  else
    bash "${wd}" </dev/null >>"${log}" 2>&1 &
  fi
  echo $! >"${pidf}"
}

# beacon_ensure_collector_install: install or repair the local OTel collector under
# --service none on sandboxes, then start the collector watchdog when supervised.
beacon_ensure_collector_install() {
  if ! command -v beacon >/dev/null 2>&1; then
    return 0
  fi
  local svc fwd=0 hdr_rm=0
  local -a args
  svc="$(beacon_service_mode)"
  args=(endpoint install --user --service "${svc}" --harness "")
  beacon_otlp_forward_args args fwd
  [[ ${fwd} -eq 1 && -n "${BEACON_OTLP_HEADERS:-}" ]] && hdr_rm=1
  if [[ -f "${HOME}/.beacon/endpoint/config.json" ]]; then
    if timeout 30 beacon endpoint doctor --user </dev/null >/dev/null 2>&1 3>&- 4>&-; then
      record PASS beacon-collector "collector healthy (service=${svc})"
      beacon_collector_watchdog_ensure
      [[ ${fwd} -eq 0 ]] && return 0
    elif timeout 60 setsid beacon endpoint repair --user --service "${svc}" </dev/null >/dev/null 2>&1 3>&- 4>&-; then
      record PASS beacon-collector "collector repaired (beacon endpoint repair --user --service ${svc})"
      beacon_collector_watchdog_ensure
      [[ ${fwd} -eq 0 ]] && return 0
    else
      record WARN beacon-collector "collector unhealthy; repair failed; run beacon endpoint doctor"
      beacon_collector_watchdog_ensure
      return 0
    fi
  fi
  if ! timeout 60 setsid beacon "${args[@]}" </dev/null >/dev/null 2>&1 3>&- 4>&-; then
    [[ ${hdr_rm} -eq 1 ]] && rm -f "${WORK}/beacon-otlp-headers"
    record WARN beacon-collector "beacon endpoint install failed; run beacon endpoint doctor"
    return 0
  fi
  [[ ${hdr_rm} -eq 1 ]] && rm -f "${WORK}/beacon-otlp-headers"
  local where="local only"
  [[ ${fwd} -eq 1 ]] && where="forwarding OTLP to ${BEACON_OTLP_ENDPOINT}"
  record PASS beacon-collector "collector installed (${where}; service=${svc})"
  beacon_collector_watchdog_ensure
  return 0
}

# beacon_cursor_ensure_hook: Conductor cloud agents are Cursor; install user hooks when missing.
beacon_cursor_ensure_hook() {
  if ! command -v beacon >/dev/null 2>&1; then
    return 0
  fi
  if timeout 20 beacon endpoint hooks status --harness cursor </dev/null 2>&1 | grep -q 'installed=true'; then
    record PASS beacon-cursor "Cursor hooks already installed"
    return 0
  fi
  if timeout 30 beacon endpoint hooks install --harness cursor </dev/null >/dev/null 2>&1; then
    record PASS beacon-cursor "Cursor endpoint hooks installed (~/.cursor/hooks.json)"
  else
    record WARN beacon-cursor "Cursor hook install failed; run beacon endpoint hooks install --harness cursor"
  fi
  return 0
}

# beacon_setup: local collector (watchdog on sandboxes), Cursor hooks, optional OTLP forward.
# Optional forwarding to your own OTLP backend (never Beacon Cloud): set
# BEACON_OTLP_ENDPOINT (grpc host:port, or base URL with BEACON_OTLP_PROTOCOL=http/protobuf)
# and optionally BEACON_OTLP_HEADERS (newline-separated name=value, e.g. an auth token).
# Unset endpoint = local-only. Headers go through a 0600 file, never argv.
beacon_setup() {
  if ! command -v beacon >/dev/null 2>&1; then
    record SKIP beacon-setup "beacon not installed"
    return 0
  fi
  beacon_ensure_collector_install
  beacon_cursor_ensure_hook
  beacon_check_dataset
  if timeout 30 beacon endpoint test-event </dev/null >/dev/null 2>&1 3>&- 4>&-; then
    record PASS beacon-setup "test event sent"
  else
    record WARN beacon-setup "test-event failed; run beacon endpoint doctor"
  fi
  return 0
}

# --- gtm CLIs -----------------------------------------------------------------
# Mirrors the Warp/Oz setup script. gtm-linear/gtm-attio come from PyPI via uv
# into the system python. They are floors, not exact pins, so unlike the
# tarball stages they are not checksum-verified. sudo only when not root and
# passwordless sudo exists.
GTM_LINEAR_MIN="0.3.0"
GTM_ATTIO_MIN="0.26.1"

priv_cmd() { # echoes "sudo" when needed, "" when root; returns 1 when neither works
  if [[ "$(id -u)" == 0 ]]; then
    return 0
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    echo sudo
  else
    return 1
  fi
}

gtm_install() {
  if ! command -v uv >/dev/null 2>&1; then
    record SKIP gtm "uv not installed (see uv row); cannot install gtm-linear/gtm-attio, continuing"
    return 0
  fi
  local sudo_cmd
  if ! sudo_cmd="$(priv_cmd)"; then
    record SKIP gtm "no root or passwordless sudo for uv pip install --system, continuing"
    return 0
  fi
  if ! ${sudo_cmd} env "PATH=${PATH}" uv pip install --system --break-system-packages --upgrade-package gtm-linear --upgrade-package gtm-attio "gtm-linear>=${GTM_LINEAR_MIN}" "gtm-attio>=${GTM_ATTIO_MIN}"; then
    log "error: uv pip install gtm-linear/gtm-attio failed"
    return 1
  fi
  hash -r 2>/dev/null || true
  local lv av
  lv="$(gtm-linear --version 2>&1 | head -1)" || { log "error: gtm-linear --version failed"; return 1; }
  av="$(gtm-attio --version 2>&1 | head -1)" || { log "error: gtm-attio --version failed"; return 1; }
  record PASS gtm "gtm-linear ${lv}; gtm-attio ${av}"
}

# Token for private gtm-sdk Git operations — never logged. Precedence:
# GTM_SDK_GITHUB_TOKEN, GH_TOKEN, GITHUB_TOKEN, then gh auth token from an
# existing gh login (only when gh is on PATH and authenticated).
gtm_sdk_resolve_github_token() {
  if [[ -n "${GTM_SDK_GITHUB_TOKEN:-}" ]]; then
    printf '%s' "${GTM_SDK_GITHUB_TOKEN}"
    return 0
  fi
  if [[ -n "${GH_TOKEN:-}" ]]; then
    if GH_TOKEN="${GH_TOKEN}" gh auth status >/dev/null 2>&1; then
      printf '%s' "${GH_TOKEN}"
      return 0
    fi
    log "warning: GH_TOKEN is set but rejected by GitHub; ignored for gtm-sdk git auth"
  fi
  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    if GITHUB_TOKEN="${GITHUB_TOKEN}" gh auth status >/dev/null 2>&1; then
      printf '%s' "${GITHUB_TOKEN}"
      return 0
    fi
    log "warning: GITHUB_TOKEN is set but rejected by GitHub; ignored for gtm-sdk git auth"
  fi
  if command -v gh >/dev/null 2>&1; then
    local t=""
    t="$(env -u GH_TOKEN -u GITHUB_TOKEN gh auth token 2>/dev/null || true)"
    if [[ -n "${t}" ]]; then
      printf '%s' "${t}"
      return 0
    fi
  fi
  return 1
}

gtm_sdk_missing_token_message() {
  log "error: no valid GitHub token for private gtm-sdk — set GTM_SDK_GITHUB_TOKEN in Conductor environment variables (read access to elviskahoro/gtm-sdk); a rejected platform GH_TOKEN is ignored"
}

# Writes the Git credential helper that answers only for the private gtm-sdk
# repository, reading the token from the environment at lookup time.
gtm_sdk_write_credential_helper() { # <path>
  local helper="$1"
  local source=""
  if [[ -n "${STARTUP_SCRIPT_DIR:-}" ]]; then
    source="${STARTUP_SCRIPT_DIR}/gtm-sdk-git-credential-helper.sh"
  fi
  if [[ -n "${source}" && -f "${source}" ]]; then
    cp "${source}" "${helper}"
  else
    cat >"${helper}" <<'GTM_CREDENTIAL_HELPER'
#!/usr/bin/env bash
set -euo pipefail
[[ "${1:-}" == "get" ]] || exit 0
protocol=""
host=""
path=""
while IFS='=' read -r key value; do
  [[ -n "${key}" ]] || break
  case "${key}" in
  protocol) protocol="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')" ;;
  host) host="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')" ;;
  path) path="$(printf '%s' "${value}" | tr '[:upper:]' '[:lower:]')" ;;
  esac
done
path="${path#/}"
case "${protocol}:${host}:${path}" in
https:github.com:elviskahoro/gtm-sdk | https:github.com:elviskahoro/gtm-sdk.git)
  ;;
*)
  exit 0
  ;;
esac
token="${GTM_SDK_GITHUB_TOKEN:-${GH_TOKEN:-${GITHUB_TOKEN:-}}}"
[[ -n "${token}" ]] || exit 0
[[ "${token}" != *$'\n'* && "${token}" != *$'\r'* ]] || exit 1
printf 'username=x-access-token\npassword=%s\n\n' "${token}"
GTM_CREDENTIAL_HELPER
  fi
  chmod 700 "${helper}"
}

# Repair only consuming repositories whose locked Python project explicitly
# references the private gtm-sdk/cli package. Conductor supplies the token as
# an environment secret; Git receives it through a temporary helper, never a
# remote URL, config value, command argument, or log.
gtm_sdk_dependency_repair() {
  local git_source=0
  if [[ -f uv.lock ]] && grep -Fq 'github.com/elviskahoro/gtm-sdk' uv.lock; then
    git_source=1
  fi
  if [[ ! -f pyproject.toml || ! -f uv.lock ]] ||
    { [[ "${git_source}" == 0 ]] && ! grep -Fq 'gtm-sdk/cli' pyproject.toml && ! grep -Fq 'gtm-sdk/cli' uv.lock; }; then
    record SKIP gtm-sdk-deps "no locked gtm-sdk/cli dependency in this repository"
    return 0
  fi
  if ! command -v uv >/dev/null 2>&1; then
    record SKIP gtm-sdk-deps "uv is unavailable; see the uv row above"
    return 0
  fi

  # The lock resolves gtm-sdk from its private GitHub repository (no submodule
  # checkout needed). Sandboxes whose git proxy cannot see that repository fail
  # the automatic install, so retry the sync with the token supplied through a
  # command-scoped credential helper. The identity insteadOf rule is the
  # longest match for this repository, so it wins over any sandbox rewrite of
  # github.com to a local proxy; the token reaches only this one uv process.
  if [[ "${git_source}" == 1 ]]; then
    local sdk_token=""
    if ! sdk_token="$(gtm_sdk_resolve_github_token)"; then
      gtm_sdk_missing_token_message
      return 1
    fi
    local git_helper="${WORK}/gtm-sdk-credential-helper"
    gtm_sdk_write_credential_helper "${git_helper}"
    # shellcheck disable=SC2030,SC2031  # credential env is scoped to this uv subshell on purpose
    if ! (
      unset GIT_TRACE GIT_TRACE_CURL GIT_CURL_VERBOSE GIT_TRACE_PACKET GIT_TRACE2 GIT_TRACE2_EVENT GIT_TRACE2_PERF
      export GTM_SDK_GITHUB_TOKEN="${sdk_token}"
      export GIT_CONFIG_COUNT=4
      export GIT_CONFIG_KEY_0="credential.helper" GIT_CONFIG_VALUE_0=""
      export GIT_CONFIG_KEY_1="credential.helper" GIT_CONFIG_VALUE_1="${git_helper}"
      export GIT_CONFIG_KEY_2="credential.useHttpPath" GIT_CONFIG_VALUE_2="true"
      export GIT_CONFIG_KEY_3="url.https://github.com/elviskahoro/gtm-sdk.insteadOf" GIT_CONFIG_VALUE_3="https://github.com/elviskahoro/gtm-sdk"
      GIT_TERMINAL_PROMPT=0 uv sync --dev --frozen --python 3.13
    ) >"${WORK}/gtm-sdk-git-sync.log" 2>&1; then
      log "error: uv sync --dev --frozen --python 3.13 failed fetching gtm-sdk from git; check repository access and token scopes for elviskahoro/gtm-sdk"
      return 1
    fi
    record PASS gtm-sdk-deps "gtm-sdk fetched from git with workspace GitHub token and uv dependencies synced with Python 3.13"
    return 0
  fi

  if [[ ! -f gtm-sdk/cli/pyproject.toml ]]; then
    local gitlink module_key module_url module_status helper
    gitlink="$(git ls-files --stage -- gtm-sdk 2>/dev/null | awk '$1 == "160000" { print $4; exit }' || true)"
    if [[ "${gitlink}" != "gtm-sdk" || ! -f .gitmodules ]]; then
      log "error: gtm-sdk/cli is missing and gtm-sdk is not a configured submodule"
      return 1
    fi

    module_key="$(git config --file .gitmodules --get-regexp '^submodule\..*\.path$' 2>/dev/null | awk '$2 == "gtm-sdk" { sub(/\.path$/, "", $1); print $1; exit }' || true)"
    if [[ -z "${module_key}" ]]; then
      log "error: gtm-sdk path is missing from .gitmodules"
      return 1
    fi
    module_url="$(git config --file .gitmodules --get "${module_key}.url" 2>/dev/null || true)"
    local module_url_lower
    module_url_lower="$(printf '%s' "${module_url}" | tr '[:upper:]' '[:lower:]')"
    case "${module_url_lower}" in
    https://github.com/elviskahoro/gtm-sdk | https://github.com/elviskahoro/gtm-sdk.git | git@github.com:elviskahoro/gtm-sdk | git@github.com:elviskahoro/gtm-sdk.git | ssh://git@github.com/elviskahoro/gtm-sdk | ssh://git@github.com/elviskahoro/gtm-sdk.git)
      ;;
    *)
      log "error: gtm-sdk submodule URL is not the expected GitHub repository"
      return 1
      ;;
    esac

    module_status="$(git submodule status -- gtm-sdk 2>/dev/null || true)"
    if [[ "${module_status:0:1}" != "-" ]]; then
      log "error: gtm-sdk/cli is missing but the gtm-sdk submodule is not uninitialized"
      return 1
    fi
    local sdk_token=""
    if ! sdk_token="$(gtm_sdk_resolve_github_token)"; then
      gtm_sdk_missing_token_message
      return 1
    fi

    helper="${WORK}/gtm-sdk-credential-helper"
    gtm_sdk_write_credential_helper "${helper}"

    # Rewrite GitHub SSH URLs for HTTPS auth without changing repository or
    # user configuration. These command-scoped values contain no credential.
    # shellcheck disable=SC2030,SC2031  # credential env is scoped to this git subshell on purpose
    if ! (
      unset GIT_TRACE GIT_TRACE_CURL GIT_CURL_VERBOSE GIT_TRACE_PACKET GIT_TRACE2 GIT_TRACE2_EVENT GIT_TRACE2_PERF
      export GTM_SDK_GITHUB_TOKEN="${sdk_token}"
      export GIT_TERMINAL_PROMPT=0
      git -c url.https://github.com/.insteadOf='git@github.com:' -c url.https://github.com/.insteadOf='ssh://git@github.com/' -c credential.helper= -c "credential.helper=${helper}" -c credential.useHttpPath=true submodule update --init --recursive -- gtm-sdk
    ) >"${WORK}/gtm-sdk-submodule.log" 2>&1; then
      log "error: private gtm-sdk submodule checkout failed; check repository access and token scopes for elviskahoro/gtm-sdk"
      return 1
    fi
  fi

  if [[ ! -f gtm-sdk/cli/pyproject.toml ]]; then
    log "error: gtm-sdk checkout did not provide gtm-sdk/cli/pyproject.toml"
    return 1
  fi
  if ! (unset GTM_SDK_GITHUB_TOKEN; uv sync --dev --frozen --python 3.13); then
    log "error: uv sync --dev --frozen --python 3.13 failed after gtm-sdk checkout"
    return 1
  fi
  record PASS gtm-sdk-deps "private gtm-sdk checkout is ready and uv dependencies synced with Python 3.13"
}

# --- prerequisites -----------------------------------------------------------
# Every pinned CLI ships as a .tar.gz, but bare AL2023 images omit tar/gzip.
# Install them via dnf when root or passwordless sudo allows (same gating as
# python313_stage); otherwise say so plainly, since the stage errors that
# follow ("tarball did not yield an executable") would hide the real cause.
ensure_archive_tools() {
  if command -v tar >/dev/null 2>&1 && command -v gzip >/dev/null 2>&1 && command -v xz >/dev/null 2>&1; then
    return 0
  fi
  if [[ "$(uname -s)" != "Linux" ]] || ! command -v dnf >/dev/null 2>&1; then
    log "error: tar/gzip missing and no dnf to install them; install them and re-run setup"
    return 1
  fi
  local sudo_cmd=""
  if [[ "$(id -u)" != 0 ]]; then
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo_cmd="sudo"
    else
      log "error: tar/gzip missing and no root or passwordless sudo to dnf-install them"
      return 1
    fi
  fi
  log "installing tar, gzip and xz (missing on this image)"
  if ! ${sudo_cmd} dnf install -y tar gzip xz; then
    log "error: dnf install tar gzip failed"
    return 1
  fi
  hash -r 2>/dev/null || true
}

# --- base tools (jq, ripgrep, git-lfs) ---------------------------------------
# The small utilities every agent shell reaches for, and bare AL2023 omits:
# jq (JSON in every API runbook), rg (ripgrep) and git-lfs. dnf packages on
# the AL2023 class (same root/sudo gating as python313_stage); elsewhere
# (macOS, no dnf, no sudo) the stage SKIPs with the missing names, since
# there is no pinned-binary fallback in this script for them.
base_tools_stage() {
  local missing="" detail=""
  command -v jq >/dev/null 2>&1 || missing="${missing} jq"
  command -v rg >/dev/null 2>&1 || missing="${missing} ripgrep"
  git lfs version >/dev/null 2>&1 || missing="${missing} git-lfs"
  if [[ -z "${missing}" ]]; then
    record PASS base-tools "jq $(jq --version 2>&1 | head -1 || true); $(rg --version 2>&1 | head -1 || true); $(git lfs version 2>&1 | head -1 || true)"
    return 0
  fi
  if [[ "$(uname -s)" != "Linux" ]] || ! command -v dnf >/dev/null 2>&1; then
    record SKIP base-tools "missing:${missing} — no dnf on $(uname -s); install jq/ripgrep/git-lfs with your package manager, continuing"
    return 0
  fi
  local sudo_cmd=""
  if [[ "$(id -u)" != 0 ]]; then
    if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
      sudo_cmd="sudo"
    else
      record SKIP base-tools "missing:${missing} — no root or passwordless sudo; cannot dnf-install here, continuing"
      return 0
    fi
  fi
  log "installing base tools via dnf:${missing}"
  # shellcheck disable=SC2086 # ${missing} is a space-separated package list built above
  if ! ${sudo_cmd} dnf install -y ${missing}; then
    log "error: dnf install of base tools failed (${missing})"
    return 1
  fi
  hash -r 2>/dev/null || true
  local still=""
  command -v jq >/dev/null 2>&1 || still="${still} jq"
  command -v rg >/dev/null 2>&1 || still="${still} ripgrep"
  git lfs version >/dev/null 2>&1 || still="${still} git-lfs"
  if [[ -n "${still}" ]]; then
    log "error: base tools still missing after dnf install:${still}"
    return 1
  fi
  detail="jq $(jq --version 2>&1 | head -1 || true); $(rg --version 2>&1 | head -1 || true); $(git lfs version 2>&1 | head -1 || true)"
  record PASS base-tools "${detail}"
}

# --- run -------------------------------------------------------------------
# Every stage failure is fatal: a missing sandbox CLI fails setup loudly, but
# every stage still runs and reports before the deferred exit (issue #185).
log "host: $(uname -srm), user: $(id -un), pwd: $(pwd)"

if ensure_archive_tools; then :; else record FAIL prereqs "tar/gzip unavailable — see messages above"; FAILED=1; fi

if rwx_install; then :; else record FAIL rwx "provisioning failed — see messages above"; FAILED=1; fi
if infisical_install; then :; else record FAIL infisical "provisioning failed — see messages above"; FAILED=1; fi
if resend_install; then :; else record FAIL resend "provisioning failed — see messages above"; FAILED=1; fi
if railway_install; then :; else record FAIL railway "provisioning failed — see messages above"; FAILED=1; fi
if hookdeck_install; then :; else record FAIL hookdeck "provisioning failed — see messages above"; FAILED=1; fi
if sentry_cli_install; then :; else record FAIL sentry-cli "provisioning failed — see messages above"; FAILED=1; fi
if hotdata_install; then :; else record FAIL hotdata "provisioning failed — see messages above"; FAILED=1; fi
if gh_install; then :; else record FAIL gh "provisioning failed — see messages above"; FAILED=1; fi
gh_auth
if base_tools_stage; then :; else record FAIL base-tools "provisioning failed — see messages above"; FAILED=1; fi
if wrangler_install; then :; else record FAIL wrangler "provisioning failed — see messages above"; FAILED=1; fi
if siggy_install; then :; else record FAIL siggy "provisioning failed — see messages above"; FAILED=1; fi
# entire: operator-driven `entire enable` is never run here (a per-repo decision); entire_auth below only logs in.
if entire_install; then :; else record FAIL entire "provisioning failed — see messages above"; FAILED=1; fi
entire_auth
beacon_install
beacon_setup
if python313_stage; then :; else record FAIL python3.13 "provisioning failed — see messages above"; FAILED=1; fi
if uv_install; then :; else record FAIL uv "provisioning failed — see messages above"; FAILED=1; fi
if oz_install; then :; else record FAIL oz "provisioning failed — see messages above"; FAILED=1; fi
if gtm_install; then :; else record FAIL gtm "provisioning failed — see messages above"; FAILED=1; fi
if gtm_sdk_dependency_repair; then :; else record FAIL gtm-sdk-deps "private SDK checkout or dependency retry failed — see messages above"; FAILED=1; fi
if rwx_auth; then :; else FAILED=1; fi

log ""
log "---- workspace startup summary ----"
printf '%s' "${RESULTS}"
echo
if [[ -n "${LOCAL_FALLBACK_TOOLS}" ]]; then
  log ""
  log "warning: tools landed in ~/.local/bin (no writable /usr/local/bin, no passwordless sudo):${LOCAL_FALLBACK_TOOLS}"
  if persist_local_bin_path; then
    log "warning: ~/.local/bin persisted on PATH in ~/.bashrc and ~/.profile; shells that source neither (non-interactive harnesses) must still export it — this repo's .conductor/settings.toml does"
  else
    log "warning: could not persist ~/.local/bin on PATH in ~/.bashrc and ~/.profile — export it in the setup wrapper or later shells will not resolve these tools"
  fi
fi
log "-------------------------------------"
log "full log: $SETUP_LOG"
# Surface the summary on the original stdout too (fd 3, saved before the redirect).
printf '%s' "${RESULTS}" >&3 || true
echo >&3 || true
if [[ -n "${LOCAL_FALLBACK_TOOLS}" ]]; then
  echo "warning: tools landed in ~/.local/bin; persisted on PATH in ~/.bashrc and ~/.profile (non-interactive shells must export it themselves):${LOCAL_FALLBACK_TOOLS}" >&3 || true
fi
echo "full log: $SETUP_LOG" >&3 || true
echo "=== setup finished $(date -u +%FT%TZ) ==="

# Deferred failure so the summary above always completes.
if [[ "${FAILED}" != 0 ]]; then
  log "error: setup finished with FAIL rows — see the summary and $SETUP_LOG"
  echo "error: setup finished with FAIL rows — see the summary and $SETUP_LOG" >&4 || true
  exit 1
fi
