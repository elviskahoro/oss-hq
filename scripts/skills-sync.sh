#!/usr/bin/env bash
# Update a consumer repo's skills via `npx skills` and open a PR when the lock changes.
# Usage: SKILLS_SYNC_TOKEN_<OWNER>=... skills-sync.sh <owner/repo> [--dry-run]
# Needs a token with contents + pull-requests write on the consumer repo and read on the skill sources.
set -euo pipefail
repo=${1:?usage: skills-sync.sh owner/repo [--dry-run]}
dry=${2:-}
branch=agent/skills-sync
# One GitHub App per owner; pick its token by the repo owner (e.g. SKILLS_SYNC_TOKEN_SANHEDRINTECH).
owner_var=SKILLS_SYNC_TOKEN_$(printf '%s' "${repo%%/*}" | tr '[:lower:]-' '[:upper:]_')
export GITHUB_TOKEN=${!owner_var:?$owner_var not set} GH_TOKEN=${!owner_var}
export DISABLE_TELEMETRY=1 DO_NOT_TRACK=1 CI=1
work=$(mktemp -d)
# Skip LFS smudge: some consumer repos exceed their LFS budget and the sync never needs LFS blobs.
export GIT_LFS_SKIP_SMUDGE=1
git clone -q "https://x-access-token:${GITHUB_TOKEN}@github.com/${repo}.git" "$work"
cd "$work"
git checkout -q -B "$branch"
# --discover is omitted on purpose: it installs every skill in each source.
# Agent detection reads $HOME; without these dirs the CLI writes to a stray ./agent/skills.
mkdir -p "$HOME/.claude" "$HOME/.codex"
rc=0
# `update` clones lock sources with the bare "owner/repo" string when an entry has no sourceUrl;
# git cannot resolve that without gh or a credential helper ("repository does not exist").
# Give every github entry an explicit https sourceUrl first (root cause of oss-hq#249).
python3 -I - <<'PY'
import json
d = json.load(open("skills-lock.json"))
for e in d.get("skills", {}).values():
    if e.get("sourceType") == "github" and not e.get("sourceUrl"):
        e["sourceUrl"] = f"https://github.com/{e['source']}.git"
open("skills-lock.json", "w").write(json.dumps(d, indent=2) + "\n")
PY
npx -y skills update -p -y --prune || rc=$?
if git diff --quiet && [ -z "$(git status --porcelain)" ]; then
  echo "No skill changes for $repo."
  exit "$rc"
fi
git status --short
git --no-pager diff --stat
[ "$dry" = "--dry-run" ] && { echo "dry run: not pushing"; exit 0; }
git add -A
# Commit as a human Vercel team member, not the bot: Vercel refuses deployments whose
# commit author is not a team member and emails a failure per sync (MSG-2872). The
# pusher stays the GitHub App; only the author identity changes.
git -c user.name="elvis kahoro" -c user.email="github@elvis.ai" commit -q -m "chore(skills): update skills via npx skills" -m "No issue: automated skills sync"
git push -q -f origin "$branch"
body=$(printf 'No issue: automated skills sync\n\nLockfile diff:\n\n```diff\n%s\n```\n' "$(git diff HEAD~1 -- skills-lock.json | head -200)")
api="https://api.github.com/repos/${repo}/pulls"
auth=(-H "Authorization: Bearer ${GITHUB_TOKEN}" -H "Accept: application/vnd.github+json")
# Capture first: `curl | grep -q` exits early, curl fails with 23 under pipefail, and a duplicate PR POST then 422s.
open_prs=$(curl -fsS "${auth[@]}" "$api?head=${repo%%/*}:${branch}&state=open")
if grep -q '"number"' <<<"$open_prs"; then
  echo "PR already open; branch updated."
else
  base=$(curl -fsS "${auth[@]}" "https://api.github.com/repos/${repo}" | python3 -c 'import json,sys;print(json.load(sys.stdin)["default_branch"])')
  python3 -c 'import json,sys;print(json.dumps({"title":"chore(skills): update skills","head":sys.argv[1],"base":sys.argv[2],"body":sys.argv[3]}))' "$branch" "$base" "$body" |
    curl -fsS "${auth[@]}" -X POST "$api" -d @- | python3 -c 'import json,sys;print(json.load(sys.stdin)["html_url"])'
fi
[ "$rc" -eq 0 ] || { echo "WARN: some skills failed to update (exit $rc)"; exit "$rc"; }
