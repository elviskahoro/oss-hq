#!/usr/bin/env bash
# Git credential helper: HTTPS auth for elviskahoro/gtm-sdk only.
# Reads GTM_SDK_GITHUB_TOKEN, else GH_TOKEN, else GITHUB_TOKEN from the environment.
# Used by scripts/conductor-startup-script-cloud.sh (copied to a temp path) and
# by consuming repos' mise [env] GIT_CONFIG_* so `mise deps install` can fetch
# private git dependencies before the startup script runs.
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