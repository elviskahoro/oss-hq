---
name: environment-preflight
description: Use at the start of a Conductor sandbox session, or before declaring that rwx, roborev, trunk, or another CLI is missing or unavailable. Probes PATH fallbacks (~/.local/bin, platform bin dirs), reads the setup log, and records command -v evidence so gate skips are not mistaken for real infrastructure failures.
---

# Environment preflight

Conductor sandboxes install CLIs during workspace setup. Fallback installs often land in `~/.local/bin` when `/usr/local/bin` is not writable; the setup wrapper exports that directory for setup steps, but a new agent shell may start without it. A bare `command -v rwx` miss in that shell is a **discovery failure**, not proof the tool is absent — see issue #336.

Run **session preflight once** at the start of substantive work (before claiming roborev or `rwx` is unavailable, before asking to skip a pre-push gate, and before telling the user to edit `~/.bashrc` for PATH). Repos with richer checks (for example `uv run python -m scripts.agent_doctor` in linear-inbox) still obey the rules below for wording and gate skips.

## Procedure

1. **Setup log** — if `~/.conductor-setup.log` exists, skim it for `tools landed in ~/.local/bin`, `FAIL`/`WARN` rows for the tool you need, and whether provisioning finished. Cite relevant lines in handoffs when they explain a miss.
2. **Probe each required CLI** (`rwx`, `gh`, … — whatever the task needs) with the block below. It tries the current `PATH`, an extended `PATH`, then known executable paths.
3. **Session `PATH`** — for every directory that yielded a binary, prepend it to `PATH` for the rest of the session (`export PATH="$HOME/.local/bin:/usr/local/bin:$PATH"` is the usual fix). Do not tell the user to fix PATH only in `~/.bashrc` or `~/.profile`; sandboxes reset, and agents often run non-interactive shells that never source those files. Durable fixes belong in the repo's Conductor **setup** wrapper (this repo: `.conductor/settings.toml` `scripts.setup`, as with the existing `export PATH="${HOME}/.local/bin:${PATH}"` after the startup script).
4. **Report honestly** — attach probe output when claiming a tool is missing. Say **not found at** the probed locations; reserve **not installed** for cases where setup log or package manager output shows provisioning never attempted or failed closed.

### Probe block (copy per tool)

```bash
probe_tool() {
  tool="$1"
  echo "preflight: ${tool}"
  path_ext="${HOME}/.local/bin:/usr/local/bin:${PATH}"
  if out="$(command -v "${tool}" 2>/dev/null)"; then
    echo "  PATH=${PATH} command -v ${tool}: ${out}"
    return 0
  fi
  echo "  PATH=${PATH} command -v ${tool}: (not found)"
  if out="$(PATH="${path_ext}" command -v "${tool}" 2>/dev/null)"; then
    echo "  PATH=${path_ext} command -v ${tool}: ${out}"
    export PATH="${path_ext}"
    return 0
  fi
  echo "  PATH=${path_ext} command -v ${tool}: (not found)"
  for candidate in \
    "${HOME}/.local/bin/${tool}" \
    "/usr/local/bin/${tool}" \
    "${HOME}/.config/${tool}/bin/${tool}"; do
  if [ -x "${candidate}" ]; then
    echo "  -x ${candidate}"
    export PATH="$(dirname "${candidate}"):${PATH}"
    return 0
  fi
  done
  return 1
}
```

After `probe_tool rwx` succeeds, continue with RWX auth per [`rwx`](../rwx/SKILL.md) (`rwx whoami`, export `RWX_ACCESS_TOKEN_<OWNER>` when needed). Roborev runs only as `rwx run .rwx/roborev.yml --wait` — there is no workspace-local `roborev` binary to probe; a missing `rwx` is what blocks the gate.

## Required gates and skips

- **Do not** request or accept skipping roborev (or any required pre-push pipeline) until preflight has been run and probe output is in the transcript. Treat an ordered skip after a failed discovery attempt as a signal to re-run preflight, not as permission to push ungated.
- **Infrastructure-unavailable** (auth, dispatch, quota) is different from **not on PATH**; only the former belongs in `unavailable (reason)` without a successful probe of `rwx`.
- If the user **explicitly** orders skipping roborev anyway, disclose the probe evidence, push, then run `rwx run .rwx/roborev.yml --wait` against the pushed HEAD as soon as `rwx` resolves, and put the verdict in the PR body's Roborev section (post-push recovery, not a substitute for the normal pre-push gate).

## Repo-specific scripts

Some repos wrap the gate in a script that locates `rwx` and prints `command -v` evidence (for example linear-inbox `scripts/prepush.sh`). Prefer that script when the repo documents it; this skill is the cross-repo baseline when no script exists.