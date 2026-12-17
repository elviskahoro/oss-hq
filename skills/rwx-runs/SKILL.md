---
name: rwx-runs
description: Use when someone wants to see, list or triage RWX runs (recent runs, what failed, which task to pull logs for), including from Warp. Wraps the rwx CLI in compact table, markdown or JSON output.
---

# RWX runs viewer

[`scripts/rwx-runs.py`](../../scripts/rwx-runs.py) gives a compact view of RWX runs. Stdlib only; auth is the rwx CLI's (export the owner's `RWX_ACCESS_TOKEN_<OWNER>` as `RWX_ACCESS_TOKEN`, see the `rwx` skill).

```
scripts/rwx-runs.py list [--limit N] [--repo R] [--failed] [--format table|json]
scripts/rwx-runs.py show RUN_ID [--format md|json]
```

- `list`: most recent runs; `--failed` filters to failed results.
- `show`: run summary plus failed tasks, each with its `rwx logs <task-id>` command.
- `--format json` is the stable shape for a UI or Warp workflow to consume.

## In Warp

Save these as Warp Drive workflows (commands with `{{repo}}` / `{{run_id}}` arguments):

- `scripts/rwx-runs.py list --failed --repo {{repo}}`
- `scripts/rwx-runs.py show {{run_id}}`

An agent can then follow the printed `rwx logs <task-id>` line to read the failure.
