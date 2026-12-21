---
name: fork-sync
description: Sync a fork submodule (pullfrog, roborev, tach) onto its upstream main by rebase, resolve conflicts as an agent, push, and bump the pointer here. Use when a fork has fallen behind upstream, when asked to sync/rebase a fork, or after upstream releases.
---

# Fork sync (rebase onto upstream main)

Invariant: each fork's `main` is `upstream/main` plus our patches — linear,
ahead-only, never a merge. Behind must be 0. The forks are submodules here:
[`forks/pullfrog`](../../forks/pullfrog) (`elviskahoro/pullfrog`, upstream
`pullfrog/pullfrog`), [`forks/roborev`](../../forks/roborev)
(`elviskahoro/roborev`, upstream `kenn-io/roborev`), and
[`forks/tach`](../../forks/tach) (`elviskahoro/tach`, upstream `gauge-sh/tach`).
[`scripts/sync-forks.sh`](../../scripts/sync-forks.sh) drives the flow;
never rebase by hand outside it.

## Flow

1. `scripts/sync-forks.sh check [name]` — read ahead/behind per fork.
2. `scripts/sync-forks.sh sync [name]` — fetch, reset local `main` to
   `origin/main`, rebase onto `upstream/main`. Refuses a dirty tree or
   unpushed local commits. On conflict it exits 3 and leaves the rebase in
   progress; resolve (below), `git add`, re-run the same command to continue.
   `git -C forks/<name> rebase --abort` restores the pre-sync state.
3. Build and test the fork in its own toolchain before pushing (pullfrog:
   `pnpm install --frozen-lockfile && pnpm build && pnpm test`).
4. `scripts/sync-forks.sh push [name]` — re-verifies upstream is an ancestor,
   no merge commits, then `push --force-with-lease`.
5. Commit the submodule pointer bump here. For pullfrog also set
   `pullfrog-ref`'s default in
   [`rwx-packages/pullfrog/rwx-package.yml`](../../rwx-packages/pullfrog/rwx-package.yml)
   to the new fork `main` SHA, bump the package `version`, publish
   (`rwx package build --publish` in that directory), and bump the `call:`
   in [`.rwx/pullfrog.yml`](../../.rwx/pullfrog.yml). The roborev RWX
   package still downloads the upstream `kenn-io` release binary; consuming
   fork patches there is a separate pin change, not part of a sync.

## Resolving conflicts

Resolve semantically, commit by commit; the script never auto-resolves.

- Upstream absorbed the patch: the rebase drops it (empty). Fine.
- Upstream removed or replaced the mechanism our patch touched (e.g.
  pullfrog #1914 moved follow-up dispatch server-side, obsoleting our
  `#21` cap in `utils/reviewCleanup.ts`): `git rebase --skip` the commit,
  including its tests. Check the upstream commit that removed it first.
- A bulk bot "Sync upstream" commit (the legacy in-fork
  `.rwx/upstream-sync.yml` pipeline): keep only fork-specific files
  (`.rwx/`, `ci/`), take `--ours` (the new base) for everything else.
- Version-only conflict resolutions in `package.json`: skip; upstream's
  version wins.
- Formatting-only hunks conflicting with upstream's reformat: take the
  upstream side, keep our semantic lines.

## Notes

- The in-fork pullfrog sync pipeline (`.rwx/upstream-sync.yml`, `ci/main.py`)
  is legacy merge-based sync. This rebase flow supersedes it — do not run
  both; a bot sync commit landing on fork `main` will just be shrunk or
  skipped at the next rebase.
- New fork patches: work on a branch inside the submodule, push there, then
  rebase that branch onto `main` and land it on `main` before syncing, so
  `main` stays the only place patches live.
- `forks/**` is excluded from tach and trunk here; each fork is linted and
  tested in its own repo.
