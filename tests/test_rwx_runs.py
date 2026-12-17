from __future__ import annotations

import importlib.util
from pathlib import Path

_SPEC = importlib.util.spec_from_file_location(
    "rwx_runs", Path(__file__).resolve().parents[1] / "scripts" / "rwx-runs.py"
)
assert _SPEC is not None and _SPEC.loader is not None
_MOD = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(_MOD)


def test_failed_tasks_parses_result_prompt() -> None:
    prompt = "# Failed task:\n\n- code.git-clone (task-id: abc123)\n- ci.lint (task-id: def456)\n"
    tasks = _MOD.failed_tasks({"ResultPrompt": prompt})
    assert [t["key"] for t in tasks] == ["code.git-clone", "ci.lint"]
    assert tasks[1]["logs"] == "rwx logs def456"


def test_summarize_run_and_table() -> None:
    run = {
        "ID": "r1",
        "RepositoryName": "repo",
        "DefinitionPath": ".rwx/ci.yml",
        "RunUrl": "https://x/r1",
        "Status": {"Execution": "finished", "Result": "failed"},
    }
    row = _MOD.summarize_run(run)
    assert row["result"] == "failed"
    assert _MOD.render_table([row]).startswith("failed")
