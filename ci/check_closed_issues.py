#!/usr/bin/env -S uv run --script
# trunk-ignore-all(pyrefly/missing-import)
# /// script
# requires-python = ">=3.13"
# dependencies = ["dagger-io==0.21.10"]
# ///
"""Dagger pipeline that runs scripts/check-closed-issues.py and posts closed issues to Slack.

    SINCE=2026-12-10T14:00:00Z GITHUB_TOKEN=... SLACK_BOT_TOKEN=... \
        dagger run uv run ci/check_closed_issues.py

GITHUB_TOKEN and SLACK_BOT_TOKEN are passed as Dagger secrets (SLACK_BOT_TOKEN and SLACK_CHANNEL are optional;
without it the script only logs). Exits with the script's exit code. .rwx/check-closed-issues.yml
runs it daily.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

import anyio
import dagger
from dagger import dag

PYTHON_IMAGE = "python:3.13-slim"
ROOT = Path(__file__).resolve().parent.parent


async def main() -> None:
    since = os.environ.get("SINCE")
    if not since:
        sys.exit("SINCE is not set")
    async with dagger.connection(dagger.Config(log_output=sys.stderr)):
        src = dag.host().directory(
            str(ROOT),
            include=["scripts/check-closed-issues.py", "watched-issues.json"],
        )
        ctr = (
            dag.container()
            .from_(PYTHON_IMAGE)
            .with_directory("/src", src)
            .with_workdir("/src")
            .with_env_variable("CACHE_BUSTER", since)
        )
        if os.environ.get("SLACK_CHANNEL"):
            ctr = ctr.with_env_variable("SLACK_CHANNEL", os.environ["SLACK_CHANNEL"])
        for name in ("GITHUB_TOKEN", "SLACK_BOT_TOKEN"):
            if os.environ.get(name):
                ctr = ctr.with_secret_variable(name, dag.set_secret(name.lower(), os.environ[name]))
        ctr = ctr.with_exec(
            ["python3", "scripts/check-closed-issues.py", "watched-issues.json", since],
            expect=dagger.ReturnType.ANY,
        )
        print(await ctr.stdout())
        print(await ctr.stderr(), file=sys.stderr)
        code = await ctr.exit_code()
    sys.exit(code)


anyio.run(main)
