---
name: rwx-run-anything
description: How agents run CI, lint, format, type checks, tests and any other command through RWX instead of local tools. Use before installing a formatter or runtime, running a check locally, or verifying work before a push.
---

# Run everything through RWX

Rule: anything you would run should run either through an **existing pipeline** (`rwx run`) or in an **`rwx sandbox`**. Do not install tools locally (`uvx ruff`, `trunk`, `.venv`, `npm i`): local results differ from CI and often cannot run in small agent sandboxes.

## 0. Auth (every session)

```bash
env | grep -o '^RW[XC]_ACCESS_TOKEN_[A-Z0-9_]*'          # names only; never print values
export RWX_ACCESS_TOKEN="$(printenv RWX_ACCESS_TOKEN_<SUFFIX>)"
rwx whoami                                                # confirm the organization
```

Tokens are scoped to one workspace. A 403 or `Not Found` means the wrong workspace: the right one is the first path segment of the run URL. If no token works, report the blocker; do not fall back to local tools.

## 1. Pick the path

| Need | Use |
| --- | --- |
| A check the repo already defines (lint, format, tests, types, integration) | `rwx run .rwx/<file>.yml --wait` |
| Ad hoc command, quick iteration, reproducing a failure | `rwx sandbox exec -- <cmd>` |
| A long-lived process (dev server, preview) | `rwx sandbox background` + `rwx sandbox tunnel` |
| No pipeline and no sandbox config for the repo | `rwx sandbox init`, then add a pipeline |

List what exists with `ls .rwx/` and the repo's CLAUDE.md/AGENTS.md. A repo's own instructions win over this guide.

## 2. Pipelines: `rwx run`

- Runs on your **local changes**, no push needed (commit or stage first so the diff is seen).
- Useful flags: `--wait`, `--target <task>`, `--init key=value`, `--json`.
- Lint pipelines (e.g. `trunk-check.yml`) usually lint the diff vs `origin/main`; `--init lint-all=true` lints the whole tree.
- Validate a pipeline file with `rwx lint .rwx/<file>.yml`.
- Read results by status, then logs: `rwx results <run-id>`, `rwx logs <task-id>`, `rwx runs list --branch <b>`, `rwx artifacts`. A green run is not proof that a step talking to a third party worked; read its logs.
- If a foreground `--wait` is killed (exit 137), dispatch with `--json` in the background and poll `rwx results <run-id> --wait`.

## 3. Sandboxes: `rwx sandbox exec`

- Config lives in `.rwx/sandbox.yml` (base image, repo, setup tasks); it persists between commands.
- Before each command, local uncommitted changes sync in; afterwards, changes made in the sandbox (such as an auto-formatter's edits) sync back to your working tree, even on failure.
- Good for: running one test file, a formatter or type checker on a path, a script, a REPL-style probe.
- Use the sandbox for iteration and the pipeline for the final, CI-identical check.

## 4. PR checks and failures

1. Push, then `rwx results --branch <branch> --wait --fail-fast` (or `rwx runs list --branch <branch>`).
2. Failed check: open the run, find the failing task, `rwx logs <task-id>`, reproduce with `rwx sandbox exec`, fix, re-run.
3. Use `gh` only for what RWX cannot do: PRs, issues, labels, review threads, non-RWX checks.

## 5. Common lint fixes

- `TRY400` (`logger.error` in `except`): `logger.exception`, or `logger.warning` for an expected no-state condition. Do not log the same event twice.
- Formatter diffs: apply what the task log shows, or let a sandbox run write them back, then re-run the pipeline.

## Docs

`rwx docs search <query>` and `rwx docs pull`; only rely on behavior in the docs or `rwx --help`. The full RWX reference is the `rwx` skill.
