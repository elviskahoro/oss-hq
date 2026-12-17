#!/usr/bin/env python3
"""Compact view of RWX runs for agents and UIs (Warp workflows, skills).

  rwx-runs.py list [--limit N] [--repo R] [--failed] [--format table|json]
  rwx-runs.py show RUN_ID [--format md|json]

Wraps `rwx runs list --json` and `rwx results --format json`; auth is the
rwx CLI's own (RWX_ACCESS_TOKEN). Stdlib only.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys

TASK_ID = re.compile(r"^- (\S+) \(task-id: (\w+)\)", re.M)


def run_rwx(*args: str) -> dict:
    proc = subprocess.run(
        ["rwx", *args], capture_output=True, text=True, check=False
    )
    out = proc.stdout
    # `rwx results` exits nonzero for failed runs but still prints JSON.
    if "{" not in out:
        sys.exit(proc.stderr.strip() or f"rwx {' '.join(args)} failed")
    return json.loads(out[out.index("{") :])


def summarize_run(run: dict) -> dict:
    status = run.get("Status") or {}
    return {
        "id": run["ID"],
        "repo": run.get("RepositoryName"),
        "branch": run.get("Branch"),
        "definition": run.get("DefinitionPath"),
        "title": run.get("Title"),
        "execution": status.get("Execution"),
        "result": status.get("Result"),
        "seconds": run.get("CompletedRuntimeSeconds"),
        "created": run.get("CreatedAt"),
        "url": run.get("RunUrl"),
    }


def failed_tasks(result: dict) -> list[dict]:
    return [
        {"key": key, "id": tid, "logs": f"rwx logs {tid}"}
        for key, tid in TASK_ID.findall(result.get("ResultPrompt") or "")
    ]


def render_table(rows: list[dict]) -> str:
    lines = []
    for r in rows:
        state = r["result"] if r["execution"] == "finished" else r["execution"]
        lines.append(
            f"{state or '?':<11} {r['repo'] or '':<24} {r['definition'] or '':<28} "
            f"{r['id']}  {r['url']}"
        )
    return "\n".join(lines)


def render_show(run: dict, tasks: list[dict]) -> str:
    lines = [
        f"# {run['repo']} {run['definition']}: {run['result'] or run['execution']}",
        f"{run['title']} ({run['branch']})",
        run["url"] or "",
    ]
    if tasks:
        lines += ["", "## Failed tasks"]
        lines += [f"- `{t['key']}`: `{t['logs']}`" for t in tasks]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="cmd", required=True)
    ls = sub.add_parser("list")
    ls.add_argument("--limit", type=int, default=20)
    ls.add_argument("--repo")
    ls.add_argument("--failed", action="store_true")
    ls.add_argument("--format", choices=["table", "json"], default="table")
    sh = sub.add_parser("show")
    sh.add_argument("run_id")
    sh.add_argument("--format", choices=["md", "json"], default="md")
    a = p.parse_args(argv)

    if a.cmd == "list":
        args = ["runs", "list", "--json", "--limit", str(a.limit)]
        if a.repo:
            args += ["--repository", a.repo]
        if a.failed:
            args += ["--result-status", "failed"]
        rows = [summarize_run(r) for r in run_rwx(*args).get("Runs", [])]
        print(json.dumps(rows, indent=2) if a.format == "json" else render_table(rows))
        return 0

    result = run_rwx("results", a.run_id, "--format", "json")
    run = summarize_run(result)
    tasks = failed_tasks(result)
    if a.format == "json":
        print(json.dumps({**run, "failed_tasks": tasks}, indent=2))
    else:
        print(render_show(run, tasks))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
