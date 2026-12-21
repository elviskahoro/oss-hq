#!/usr/bin/env bash
# Sync fork submodules onto their upstream main by rebase, so each fork's
# main is always upstream/main plus our patches (linear, ahead-only).
#
# Usage:
#   scripts/sync-forks.sh check [name...]        ahead/behind report (default)
#   scripts/sync-forks.sh sync [--push] [name...]
#   scripts/sync-forks.sh push [name...]         verify, then force-with-lease
#
# Names: roborev, pullfrog, tach (default: all). Run from the repo root.
#
# sync never resolves conflicts itself. On conflict it exits 3 with the
# rebase left in progress: resolve the files, `git add` them in the
# submodule, and re-run this script to continue. `git -C forks/<name>
# rebase --abort` restores the pre-sync state.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

# name|path|fork-url|upstream-url
forks=(
  "roborev|forks/roborev|https://github.com/elviskahoro/roborev.git|https://github.com/kenn-io/roborev.git"
  "pullfrog|forks/pullfrog|https://github.com/elviskahoro/pullfrog.git|https://github.com/pullfrog/pullfrog.git"
  "tach|forks/tach|https://github.com/elviskahoro/tach.git|https://github.com/gauge-sh/tach.git"
)

mode="${1:-check}"
case "$mode" in
  check | sync | push) ;;
  *)
    echo "usage: $0 check|sync [--push]|push [fork...]" >&2
    exit 2
    ;;
esac
[ $# -gt 0 ] && shift

want_push=0
selected=()
for arg in "$@"; do
  if [ "$arg" = "--push" ]; then
    want_push=1
  else
    selected+=("$arg")
  fi
done
if [ "$mode" = push ]; then want_push=1; fi

matches() { # name -> 0 if selected (or none selected)
  local name="$1" s
  [ "${#selected[@]}" -eq 0 ] && return 0
  for s in "${selected[@]}"; do [ "$s" = "$name" ] && return 0; done
  return 1
}

rebase_in_progress() { # dir
  local gd
  gd="$(git -C "$1" rev-parse --git-dir)"
  [ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ]
}

counts() { # dir -> "ahead behind" of HEAD vs upstream/main
  git -C "$1" rev-list --left-right --count upstream/main...HEAD | awk 'NR==1 {print $2" "$1}'
}

ensure_remotes() { # dir fork-url upstream-url
  local dir="$1" fork="$2" upstream="$3" url
  url="$(git -C "$dir" remote get-url origin 2>/dev/null || true)"
  [ "$url" = "$fork" ] || { echo "error: $dir origin is '$url', want $fork" >&2; exit 2; }
  if ! git -C "$dir" remote get-url upstream >/dev/null 2>&1; then
    git -C "$dir" remote add upstream "$upstream"
  fi
  url="$(git -C "$dir" remote get-url upstream)"
  [ "$url" = "$upstream" ] || { echo "error: $dir upstream is '$url', want $upstream" >&2; exit 2; }
}

fetch_all() { # dir
  git -C "$1" fetch -q upstream main
  git -C "$1" fetch -q origin main
}

verify_ahead_only() { # dir name
  local dir="$1" name="$2" ahead merges
  git -C "$dir" merge-base --is-ancestor upstream/main HEAD || {
    echo "error: $name HEAD does not contain upstream/main" >&2; exit 1; }
  merges="$(git -C "$dir" rev-list --merges upstream/main..HEAD)"
  [ -z "$merges" ] || { echo "error: $name has merge commits after rebase" >&2; exit 1; }
  ahead="$(git -C "$dir" rev-list --count upstream/main..HEAD)"
  if [ "$ahead" -eq 0 ]; then
    echo "warn: $name is exactly upstream/main (patches all upstreamed)" >&2
  fi
}

do_check() { # dir name fork-url upstream-url
  local dir="$1" name="$2" ahead behind state
  if rebase_in_progress "$dir"; then
    echo "fork=$name state=rebase-in-progress (resolve conflicts, then re-run sync)"
    return 0
  fi
  ensure_remotes "$dir" "$3" "$4"
  fetch_all "$dir"
  read -r ahead behind <<<"$(counts "$dir")"
  state=diverged
  [ "$behind" -eq 0 ] && state=synced
  [ "$ahead" -eq 0 ] && [ "$behind" -eq 0 ] && state=upstream
  echo "fork=$name ahead=$ahead behind=$behind state=$state head=$(git -C "$dir" rev-parse --short HEAD)"
}

do_sync() { # dir name
  local dir="$1" name="$2" before after ahead
  ensure_remotes "$dir" "$3" "$4"
  if rebase_in_progress "$dir"; then
    echo "fork=$name resuming rebase"
    if ! GIT_EDITOR=true git -C "$dir" rebase --continue >/dev/null 2>&1; then
      report_conflict "$dir" "$name"
      return 3
    fi
  else
    [ -z "$(git -C "$dir" status --porcelain)" ] || {
      echo "error: $dir is dirty; commit or stash first" >&2; exit 2; }
    fetch_all "$dir"
    if git -C "$dir" merge-base --is-ancestor upstream/main main 2>/dev/null; then
      # Local main already contains upstream (e.g. an agent finished the
      # rebase by hand): keep it and fall through to verify/push.
      git -C "$dir" checkout -q main
      echo "fork=$name already contains upstream/main"
    else
      # Refuse to strand unpushed local commits: main must equal origin/main.
      if [ "$(git -C "$dir" rev-parse main)" != "$(git -C "$dir" rev-parse origin/main)" ]; then
        echo "error: $dir local main has commits not on origin/main; push or reset them first" >&2
        exit 2
      fi
      git -C "$dir" checkout -q -B main origin/main
      before="$(git -C "$dir" rev-list --count upstream/main..HEAD)"
      if ! git -C "$dir" rebase upstream/main >/dev/null 2>&1; then
        report_conflict "$dir" "$name"
        return 3
      fi
      after="$(git -C "$dir" rev-list --count upstream/main..HEAD)"
      echo "fork=$name rebased patches=$after (was $before; empty/upstreamed commits dropped)"
    fi
  fi
  verify_ahead_only "$dir" "$name"
  ahead="$(git -C "$dir" rev-list --count upstream/main..HEAD)"
  if [ "$want_push" -eq 1 ]; then
    git -C "$dir" push -q --force-with-lease origin main:main
    echo "fork=$name pushed ahead=$ahead head=$(git -C "$dir" rev-parse HEAD)"
  else
    echo "fork=$name rebased-local ahead=$ahead head=$(git -C "$dir" rev-parse --short HEAD) (push with: $0 push $name)"
  fi
}

report_conflict() { # dir name
  echo "fork=$2 conflict: rebase stopped; resolve in $1, git add, then re-run this script (or rebase --abort)" >&2
  git -C "$1" status --short | sed 's/^/  /' >&2
}

rc=0
for entry in "${forks[@]}"; do
  IFS='|' read -r name dir fork_url upstream_url <<<"$entry"
  matches "$name" || continue
  [ -d "$dir/.git" ] || [ -f "$dir/.git" ] || {
    echo "error: $dir not initialized (git submodule update --init $dir)" >&2; exit 2; }
  case "$mode" in
    check) do_check "$dir" "$name" "$fork_url" "$upstream_url" ;;
    sync) do_sync "$dir" "$name" "$fork_url" "$upstream_url" || rc=$? ;;
    push)
      ensure_remotes "$dir" "$fork_url" "$upstream_url"
      fetch_all "$dir"
      git -C "$dir" checkout -q main
      verify_ahead_only "$dir" "$name"
      git -C "$dir" push -q --force-with-lease origin main:main
      echo "fork=$name pushed head=$(git -C "$dir" rev-parse HEAD)"
      ;;
  esac
done
exit "$rc"
