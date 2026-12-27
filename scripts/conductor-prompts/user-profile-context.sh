#!/usr/bin/env bash
# Print durable user profile preferences for agent sessions (non-blocking).
set -euo pipefail

profile_path="${CONDUCTOR_USER_PROFILE:-$HOME/.conductor/user-profile.toml}"
if [[ ! -f "$profile_path" ]]; then
  echo "User profile: none ($profile_path missing)"
  exit 0
fi

runner=""
if [[ -f ci/user_profile.py ]]; then
  runner=(python3 ci/user_profile.py)
elif script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" && [[ -f "$script_dir/../../ci/user_profile.py" ]]; then
  runner=(python3 "$script_dir/../../ci/user_profile.py")
fi

if [[ ${#runner[@]} -eq 0 ]]; then
  echo "warning: ci/user_profile.py not found; profile exists at $profile_path but cannot be rendered"
  exit 0
fi

CONDUCTOR_USER_PROFILE="$profile_path" "${runner[@]}" context