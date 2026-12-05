---
name: rwx-trunk-check
description: Run a repo's Trunk lint/format pipeline through RWX instead of installing formatters locally (no uvx, no local trunk). Use when you need to format or lint changed files, fix Ruff or TRY400 warnings, or verify lint before a push.
---

# Format and lint through RWX

If the repo has `.rwx/trunk-check.yml`, dispatch it from the CLI. It runs Ruff, Trunk and tach on the same managed environment as CI, so do not reach for `uvx ruff`, a local `trunk`, or a `.venv`.

```bash
export RWX_ACCESS_TOKEN="$(printenv RWX_ACCESS_TOKEN_<WORKSPACE>)"   # names: env | grep -o '^RW[XC]_ACCESS_TOKEN_[A-Z0-9_]*'
rwx whoami                                  # confirm the organization before running
rwx run .rwx/trunk-check.yml --wait         # lints the diff vs origin/main
rwx run .rwx/trunk-check.yml --wait --init lint-all=true   # whole tree
```

- Runs on your local changes; no push needed. Commit or stage first so the diff is seen.
- A green status is the result. On failure: `rwx results <run-id>` then `rwx logs <task-id>`; the logs show the formatter diff to apply by hand.
- Never print token values. If the token is missing or the organization is wrong, report the blocker instead of falling back to local tools.
- If the run is killed with exit 137 in a small sandbox, dispatch with `--json` in the background and poll `rwx results <run-id> --wait`.

## Common fixes

- `TRY400` (`logger.error` inside `except`): use `logger.exception`, or `logger.warning` when it is an expected no-state condition rather than a real exception. Do not log the same event twice.
