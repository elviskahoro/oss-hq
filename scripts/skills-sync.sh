#!/usr/bin/env bash
# Update a consumer repo's skills via `npx skills` and open a PR when the lock changes.
# Usage: SKILLS_SYNC_TOKEN=... skills-sync.sh <owner/repo> [--dry-run]
# Needs a token with contents + pull-requests write on the consumer repo and read on the skill sources.
set -euo pipefail
repo=${1:?usage: skills-sync.sh owner/repo [--dry-run]}
dry=${2:-}
branch=agent/skills-sync
export GITHUB_TOKEN=${SKILLS_SYNC_TOKEN:?SKILLS_SYNC_TOKEN not set} GH_TOKEN=$SKILLS_SYNC_TOKEN
export DISABLE_TELEMETRY=1 DO_NOT_TRACK=1 CI=1
work=$(mktemp -d)
git clone -q "https://x-access-token:${GITHUB_TOKEN}@github.com/${repo}.git" "$work"
cd "$work"
git checkout -q -B "$branch"
# --discover is omitted on purpose: it installs every skill in each source.
npx -y skills update -p -y --prune
if git diff --quiet && [ -z "$(git status --porcelain)" ]; then
  echo "No skill changes for $repo."
  exit 0
fi
git status --short
git --no-pager diff --stat
[ "$dry" = "--dry-run" ] && { echo "dry run: not pushing"; exit 0; }
git add -A
git -c user.name="skills-sync" -c user.email="skills-sync@users.noreply.github.com" commit -q -a "chore(skills): update skills via npx skills" -m "No issue: automated skills sync"
git push -q -f origin "$branch"
body=$(printf 'No issue: automated skills sync\n\nLockfile diff:\n\n```diff\n%s\n```\n' "$(git diff HEAD~1 -- skills-lock.json | head -200)")
gh pr view "$branch" --repo "$repo" >/dev/null 2>&1 || gh pr create --repo "$repo" --head "$branch" --title "chore(skills): update skills" --body "$body"
