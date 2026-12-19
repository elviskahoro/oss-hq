# Migration prompt: RWX (native cached pipeline) + Dagger (portable core, local parity)

> Paste everything below the line into an agent working in the target repo.
> It is repo-agnostic. Do not edit it per repo; the agent discovers the stack.

---

## Role and goal

You are migrating this repository's CI to a **dual-mode** architecture. One entry
point per check (`ci/run.sh <subcommand>`) runs in two places:

1. **In RWX (cloud): natively, on RWX primitives, maximally cached.** RWX tasks
   install the toolchain and dependencies once, under tight content-cache
   `filter`s (plus an incremental `tool-cache`), and the test task executes the
   check **directly on the runner** — no Dagger engine, no image pulls, no
   second dependency install inside a container. Parallel shards
   (`parallel: N` + Captain partitioning) share those cached tasks instead of
   each rebuilding an image. This is the measured fast path: in the reference
   repo it took the pytest task from 272s (Dagger rebuild per run on one node)
   to cached-deps + 4-way sharding (Appendix A).
2. **Locally (and for the subcommands RWX cannot run natively): through
   Dagger.** The same `ci/run.sh <subcommand>` invokes a plain Dagger SDK
   program in `ci/` (no Dagger module) which builds a hermetic container —
   pinned toolchain binaries copied in, lockfile-only install layer, cache
   volumes — and runs the *same underlying runner script* the native path
   execs. A developer with only Docker + the `dagger` CLI + `uv` gets the same
   result as CI from a clean clone, with Dagger's engine cache doing locally
   what RWX's caches do in the cloud.

Non-negotiable properties:

- **One logic implementation per check.** The native path and the Dagger path
  must both exec the same repo script/function (e.g. `scripts/run_pytest.py`,
  `make test`, `cargo test`). If you find yourself writing check logic twice —
  once in YAML, once in `ci/main.py` — stop and restructure.
- **Behaviour preserved.** Same checks, same pass/fail semantics, same
  triggers, same secrets handling, same required status-check names.
- **Local parity is a deliverable, not a hope.** `ci/run.sh all` from a clean
  clone, no RWX, no CI env vars, must work. Every env var the cloud path sets
  (`VENV_DIR`, `CI_PYTHON`, `CI_CACHE_DIR`, …) must be optional locally.

Do not start by writing code. Follow the phases in order and report at each gate.

### The three caches (understand these before designing anything)

RWX and Dagger have *different* caches; the architecture layers them:

| Cache | Keyed on | On hit | On miss | Lifetime |
| --- | --- | --- | --- | --- |
| **RWX content cache** | Task definition + `filter`ed input files + upstream task filesystems | Task skipped entirely, output replayed | Task executes from scratch (or from tool-cache, below) | Indefinite while inputs unchanged; bust with `cache: {ttl: …}`, eviction, or input change |
| **RWX tool-cache** | Task name in a vault (`tool-cache: <run>-<task>` under a top-level `tool-cache: {vault: <repo>-main}`) | — (checked after content miss) | Task executes **incrementally on top of** the previous run's filesystem layer(s): initial layer + up to 3 incremental layers, then reset | **48h TTL from creation/last reset — incremental writes do not extend it.** Refresh with a `cache-rebuild` trigger (below) |
| **Dagger engine cache** (local / `docker: true` tasks only) | Content-addressed operation graph (image, files, exec args, cache-volume mounts) | Layer reused, exec not re-run | Exec runs; `with_mounted_cache` volumes persist across runs on that engine | Persists on the machine/engine; on RWX the engine is ephemeral, so seed it from `CI_CACHE_DIR` (see §2.5) |

Consequences that drive the whole design:

- A task that `use:`s the checkout gets a new content key every commit. Keep
  install/toolchain tasks **off** the checkout (`filter` to lockfiles/manifests
  only, or no `use:` at all) so they stay hits across source commits.
- `filter` only restricts the *workspace* files in the key. A venv inside the
  workspace is both key-visible and huge — install it **outside** the repo
  (`$HOME/venv`) and export its path (see §2.4).
- Tool-cache is for the *miss* path: a lockfile bump re-runs `deps`, but
  starting from the previous venv/cache turns minutes into seconds.
- Verify every YAML key (`filter`, `tool-cache`, `parallel`, `docker`,
  `call`, `cache`, `on.cache-rebuild`) against current `rwx docs` — Phase 0.
  Do not write RWX YAML from memory.

## Phase 0: Ground yourself in current docs (mandatory)

- Read the repo's `AGENTS.md` / `CLAUDE.md` and any `skills/` directory first.
  Repo instructions override this prompt. If the repo has an `rwx` skill, read
  it; otherwise install the official skills (`rwx-cloud/skills`: `rwx`,
  `migrate-from-gha`, `review-gha-migration`).
- RWX: check `rwx whoami` (token must belong to the repo's owning org; switch
  `RWX_ACCESS_TOKEN_<OWNER>` on not-found/unauthorized — never print it). Then
  pull, in full, not from memory:
  - `rwx docs pull /migrating/rwx-reference`
  - `rwx docs pull /docs/caching` — cache keys, `filter`, `cache: false`, `cache.ttl`
  - `rwx docs pull /docs/tool-caches` — layers, 48h TTL, vault write-gating, eviction
  - `rwx docs pull /docs/cache-rebuild-triggers` — `on.cache-rebuild`, `target:`
  - `rwx docs pull /docs/parallelism` — `parallel: N`, `matrix:`, values parallelism, `$RWX_PARALLEL_INDEX/TOTAL`
  - `rwx docs pull /docs/filtering-files`, `/docs/environment-variables` (`env:`, `$RWX_ENV`, `$RWX_VALUES`), `/docs/local-packages` + `/docs/call` (`.rwx/packages/*.yml` reuse), `/docs/docker` (`docker: true` vs `preserve-data`, `background-processes:`)
  - `rwx docs search "<topic>"` for anything else (captain partitioning, vaults, artifacts, sandboxes).
  Use Bash for docs, not WebFetch.
- Dagger: the primary reference is the **client-libraries / Python SDK docs**
  (https://docs.dagger.io/reference/client-libraries and
  https://docs.dagger.io/reference/sdks/python): a plain program using the
  `dagger-io` SDK from PyPI, **no module**. Confirm exact names there for
  `dag.container().from_`, `with_file`, `with_directory(..., exclude=)`,
  `with_mounted_cache(path, dag.cache_volume(name), source=…)`,
  `with_exec(..., expect=dagger.ReturnType.ANY)` + `exit_code()`,
  `dag.set_secret` / `with_secret_variable`, `as_service()` / `with_service_binding`,
  `Directory.export()` / `File.export()`. The `dagger/skill` is secondary and
  module-oriented — ignore anything in it that assumes a module.
  **Do not create a Dagger module and do not create `dagger.toml` /
  `dagger.json` / `dagger-module.toml`. Do not run `dagger init`,
  `dagger module install`, or `dagger generate`.**
- Version pairing (verified in this org's working pipelines): pin Dagger CLI,
  `dagger-io` SDK and the engine image (`registry.dagger.io/engine:vX`) in
  lockstep on the same release line — this org runs the **0.21.x** line
  (e.g. `0.21.8`; check for a newer 0.21.x patch and use it consistently
  everywhere). On 0.21.x the entry point is `dagger run`. Dagger 1.0 renamed
  it to `dagger api with-session` — if you re-pin to 1.x, update the entry
  point at *every* site (`ci/run.sh`, `.rwx/*.yml`, docs) in the same change.
- Record exact versions (RWX CLI, Dagger CLI/engine, base images digested or
  tagged, language toolchains, every fixture binary) in your notes. You will pin them all.

## Phase 1: Inventory the existing pipeline (read-only)

Produce a table of every task in every `.rwx/*.yml` (and any leftover GitHub
Actions workflow, Makefile, scripts, `package.json` scripts, Bazel targets,
pre-commit config that CI relies on):

| Task | Purpose | Inputs (files/globs) | Env/secrets | Depends on | Outputs/artifacts | Cacheable? | Currently slow? |

Also capture: triggers, matrix/parallelism, services (databases, browsers,
emulators), required secrets and which org/vault they come from, artifact
consumers, required status-check names (branch protection depends on them; do
not rename without saying so), and measured wall time per task from
`rwx results` / `rwx runs list` if available.

**Fixture sweep (do not skip).** Grep the test suite for subprocess calls and
env guards — `subprocess`, `shutil.which`, `REQUIRE_*`, `skipif`, binary names
(`cue`, `node`, `chromium`, `ffmpeg`, compilers…). Every external binary a
fixture shells out to is a toolchain pin the *native* RWX path must install as
its own cached task (§2.4) and the Dagger path must copy into `_base()` (§2.6).
A fixture that silently skips when the binary is missing passes in one mode
and actually runs in the other — that is a parity bug. Where tests already
honour a `REQUIRE_<TOOL>=1` guard, keep it and set it in both modes so a
missing tool fails loud instead of skipping.

Classify every task into three layers, then assign each Layer C subcommand a
**mode** (decision tree in §2.2):

- **Layer A: Environment prep (RWX-native, cached).** OS packages, language
  runtime (`python/install`, etc.), package-manager install, dependency sync,
  fixture binaries, codegen. Deterministic given its inputs, slow to repeat,
  no checkout reads beyond manifests. Keep in RWX so the content cache and
  tool-cache apply.
- **Layer B: Fan-out/orchestration (RWX-native).** Triggers, skip/scope gates,
  matrices and `parallel:` shards, Captain reporting, gating, notifications,
  deploy steps, anything needing RWX-only features or secrets that should not
  enter local runs.
- **Layer C: Toolchain core (the checks).** Test suites, builds, lint,
  typecheck, integration tests, packaging — logic that must run **both**
  natively in RWX (when eligible) **and** via Dagger locally. Implemented once
  in repo runner scripts; exposed as `ci/run.sh` subcommands.

Gate 1: summarize the table, the A/B/C split, and the per-subcommand mode
assignment. Flag anything ambiguous. Continue unless genuinely blocked.

## Phase 2: Design

### 2.1 Layout

```
ci/
  README.md           # local + CI usage, modes, cache behavior, env/secrets (Gate 2 draft)
  main.py             # plain Python Dagger SDK program; subcommands mirror run.sh
  pyproject.toml      # ci/ deps only (dagger-io==X.Y.Z pinned, same line as CLI)
  uv.lock
  run.sh              # THE entry point, both modes: ci/run.sh <subcommand> [args...]
.rwx/
  <pipeline>.yml      # Layer A + B tasks; final task(s) call ci/run.sh
  packages/
    dagger.yml        # reusable: CLI install + SDK venv + engine pre-pull (only if a task needs Dagger in cloud)
    uv.yml            # reusable uv install, if >1 pipeline needs it
```

The language of `ci/` is **Python**, regardless of the repo's primary language
(the Dagger Python SDK, `dagger-io`). Prefer `uv` with the repo's existing
convention; sharing the root `pyproject.toml`/`uv.lock` is fine (add a pinned
`ci` dependency group) — but a separate `ci/` project keeps the dirty-tree /
cache-key blast radius smallest. Entry point everywhere:
`dagger run python ci/main.py <subcommand>` (0.21.x), wrapped by `ci/run.sh`.
`pyproject.toml` for Python deps is fine; the ban is only on Dagger's own
module config files.

Design `run.sh` so subcommands take trailing args after `--` through to the
underlying runner (`ci/run.sh test -- -k foo`), because Captain's
`--partition-command` / `--retry-command` append test selections that way.

### 2.2 Mode decision tree (per Layer C subcommand)

For each subcommand, in order:

1. **Can RWX prepare everything it needs as cached Layer A tasks?** (toolchain
   + locked deps + fixture binaries; no container-only requirement) →
   **native-in-RWX eligible**: final RWX task(s) call `ci/run.sh <sub>` which
   detects the prepared environment and execs the runner directly. Locally the
   same subcommand goes through Dagger. *This is the default for test / lint /
   typecheck / build subcommands.*
2. **Needs a container daemon, service containers, a browser sandbox, a
   secret-proxy isolation boundary, or multi-image assembly?** →
   **Dagger-required**: RWX task uses `docker: true` + the `packages/dagger.yml`
   package (§2.5); locally identical. Examples: live-API integration with
   credential isolation, headless-browser agents, deploys that must not trust
   repo code with the token.
3. **Pure orchestration with no local value** (notifications, queueing,
   result-gating)? → stays Layer B in RWX only; do not force it into `ci/`.

Never implement the same check twice for two modes. The Dagger function and
the native branch both exec the same runner (`scripts/run_pytest.py`,
`scripts/run_tach.py`, a Makefile target…); they differ only in *where* the
process runs and who prepared its environment.

### 2.3 `ci/run.sh`: the dual-mode dispatcher

`run.sh` is the contract. Detection must be by **presence of the prepared
environment**, not by hostname or a guessed "am I in CI" flag, so a developer
can reproduce the native path locally too (and CI can force the Dagger path by
unsetting the marker during debugging):

```bash
#!/usr/bin/env bash
# ci/run.sh <subcommand> [args...]  — native on RWX when deps were prepared, else Dagger.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Native fast path: RWX `deps` task exported VENV_DIR (see §2.4). Same runner
# script Dagger execs in the container — one implementation, two hosts.
if [[ ${1:-} == test && -n ${RWX_RUN_ID:-} && -d ${VENV_DIR:-/nonexistent} ]]; then
  shift; [[ ${1:-} == -- ]] && shift
  cd "${root}"
  exec python scripts/run_pytest.py -q --report-log=pytest-results.json "$@"
fi
# Dagger path (local + Dagger-required subcommands). CI_PYTHON is the RWX-cached
# SDK venv interpreter; locally uv provisions it from ci/ at the pinned lockfile.
if [[ -n ${CI_PYTHON:-} ]]; then
  exec dagger run "${CI_PYTHON}" "${root}/ci/main.py" "$@"
fi
exec dagger run uv run --project "${root}/ci" --frozen python "${root}/ci/main.py" "$@"
```

Rules:

- The native branch is **per-subcommand opt-in** (only subcommands classified
  native-eligible in §2.2). Everything else falls through to Dagger — in CI
  and locally — so there is no mode where a subcommand silently does nothing.
- `CI_PYTHON` may be set only by the RWX SDK-install task (§2.5). Locally it
  is unset and `uv run --project ci --frozen` provides the pinned SDK.
- `run.sh` must work from any cwd (resolve `root` from `BASH_SOURCE`) and must
  `exec` so exit codes propagate untouched.
- Document the force-Dagger escape hatch: `RWX_RUN_ID= ci/run.sh test` (or
  unsetting `VENV_DIR`) runs the container path even on RWX, for debugging
  parity bugs. Conversely, a developer with a prepared venv can point
  `VENV_DIR` at it and skip Docker locally — note it in `ci/README.md`.

### 2.4 Layer A: RWX-native cached prep (the speed)

Shape each prep task so its content key changes **only** when its true inputs
change. The canonical Python/uv shape (adapt the same discipline to
npm/pnpm/cargo/go/gradle — manifests + lockfile in `filter`, store outside the
workspace, export paths):

```yaml
base:
  image: ubuntu:24.04
  config: rwx/base 1.2.0

# Only main-unlocked runs write tool caches; PR runs restore read-only.
tool-cache:
  vault: <repo-owner>-main

tasks:
  - key: code
    call: git/clone 2.4.2
    with: { repository: "${{ init.repository }}", ref: "${{ init.commit-sha }}" }

  - key: uv-install
    call: ${{ run.dir }}/packages/uv.yml   # or pinned published package

  - key: python
    call: python/install 2.0.3
    with: { python-version: "3.14.7" }     # exact pin; bump deliberately

  # KEYED ON THE LOCKFILE ONLY: stays a content-cache hit across source commits.
  # Venv OUTSIDE the workspace so the final task's filter doesn't include it;
  # UV_LINK_MODE=copy avoids hardlink failures across filesystems (home cache -> /var/mint-workspace).
  - key: deps
    use: [code, uv-install, python]
    filter: [pyproject.toml, uv.lock]
    tool-cache: <run-name>-deps        # incremental restore when the lockfile DOES change
    run: |
      set -euo pipefail
      export UV_PROJECT_ENVIRONMENT="$HOME/venv"
      export UV_LINK_MODE=copy
      uv sync --frozen --no-install-project --group dev --python "$(command -v python3)"
      echo "$HOME/venv/bin" >> "$RWX_ENV/PATH"
      echo "$HOME/venv" >> "$RWX_ENV/VENV_DIR"   # consumed by ci/run.sh's native branch
```

Per-tool rules:

- **One cached task per fixture binary** found in the Phase 1 sweep (cue, node,
  compilers, browsers…). Pin version + sha256 of the release tarball, verify
  with `sha256sum -c -`, install to `$HOME/.local/bin`, export PATH via
  `$RWX_ENV` (reference implementation in Appendix A). These tasks have **no
  `use:`** (or `use` only on version-pin files) so they cache-hit indefinitely;
  add `cache: {ttl: 7 days}` only if you intentionally track a moving tool.
- **Export real paths, never hardcode.** Downstream tasks run in fresh
  filesystems; `$HOME`, venv and tool dirs differ per task. Every prep task
  appends to `$RWX_ENV/PATH` and named vars (`VENV_DIR`, `TOOLCHAIN_DIR`,
  `DAGGER_VERSION`, `CI_PYTHON`). `run.sh` and the final tasks consume only
  these exported vars.
- **Tool-cache naming:** `<run-file-stem>-<task-key>`, unique per vault
  (e.g. `tests-pytest`, `dispatch-issues-dispatch-issues`). The vault
  (`<repo>-main`) must be unlocked only for the protected branch so PR runs
  restore main's cache read-only and never poison it. Confirm the vault exists
  and its unlock rule before wiring `tool-cache:` — a missing/locked vault
  silently changes write behaviour.
- **Filter discipline, per task:** ask "which files, if changed, should
  re-run this?" Install tasks: manifests + lockfile only. Toolchain tasks:
  the pin script only, or nothing. Final task: the full source globs the check
  reads (keep this list in sync across every pipeline that shares it — a
  comment in the YAML saying so, as the reference repo does). A doc-only change
  must invalidate **nothing** but (at most) the final task; if it busts `deps`,
  the filters are wrong.
- **`cache: false`** only where reuse is actively wrong: live-API/integration
  tasks that must talk to the real service every run, cache-rebuild-forced
  reruns. Note `cache: false` also disables that task's tool-cache.
- **`on.cache-rebuild`** (§2.5) refreshes tool-caches before their 48h TTL and
  re-warms content cache from `main`. Target only the prep/final tasks with
  side-effect-free inits — never deploys.

### 2.5 RWX wiring for the Dagger-required path (local package + engine warm)

Subcommands that still need Dagger in the cloud (§2.2 class 2) share one
**local package** so the CLI/SDK/engine setup is written once:

```yaml
# .rwx/packages/dagger.yml — caller supplies `code` and `uv-install` via use:
package: true
tasks:
  - key: cli-install            # NO use: -> cache hit across all commits
    run: |
      set -euo pipefail
      version="0.21.8"          # SAME line as dagger-io in ci/pyproject.toml
      archive="$(mktemp)"; trap 'rm -f "${archive}"' EXIT
      curl -fsSL "https://dl.dagger.io/dagger/releases/${version}/dagger_v${version}_linux_amd64.tar.gz" -o "${archive}"
      echo "<sha256-from-release-checksums.txt>  ${archive}" | sha256sum -c -
      mkdir -p "$HOME/.local/bin"; tar -C "$HOME/.local/bin" -xzf "${archive}" dagger
      echo "$HOME/.local/bin" >> "$RWX_ENV/PATH"
      echo "$version" >> "$RWX_ENV/DAGGER_VERSION"
  - key: sdk-install            # filtered to ci/'s lockfile: hit across source commits
    use: package.use
    filter: [ci/pyproject.toml, ci/uv.lock]
    run: |
      set -euo pipefail
      (cd ci && uv sync --frozen)
      echo "$PWD/ci/.venv/bin/python" >> "$RWX_ENV/CI_PYTHON"
  - key: engine-warm            # so the Dagger task doesn't pay the cold engine pull
    use: cli-install
    docker: preserve-data       # without a docker: key there is NO daemon: "Cannot connect to the Docker daemon"
    run: |
      set -euo pipefail
      for i in 1 2 3; do docker pull "registry.dagger.io/engine:v${DAGGER_VERSION:?}" && exit 0; sleep 5; done
      exit 1
```

Calling pipeline:

```yaml
  - key: dagger
    use: [code, uv-install]
    call: ${{ run.dir }}/packages/dagger.yml

  - key: <check>
    use: [code, dagger, captain]        # + deps/toolchain tasks if native-eligible with Dagger fallback
    docker: true                        # Dagger engine needs a daemon
    timeout: 30m                        # default is 10m; cold runs die otherwise
    tool-cache: <run>-<check>           # only if it exports a reusable cache dir (§2.6)
    run: ci/run.sh <subcommand>
```

Cache-rebuild trigger (add to every pipeline that uses a tool-cache):

```yaml
on:
  cache-rebuild:
    target: [<prep-task>, <final-task>]   # deps/checks only — no deploys, no side effects
    init: { commit-sha: "${{ event.git.sha }}", mode: "full" }
```

Seed/export of Dagger-side caches across RWX runs (§2.6): an earlier task
exports `CI_CACHE_DIR` via `$RWX_ENV`; the Dagger program seeds its cache
volume from it and — only when `CI_CACHE_WRITE=true` (set on main /
cache-rebuild runs) — exports it back for the tool-cache. Exporting multi-GB
caches on every PR run wastes minutes; gate it.

**Confirm early** that the runner can run the Dagger engine (`docker: true`
task succeeds at all) with a spike `rwx run` before building everything.
Dagger cannot run in Conductor cloud sandboxes (no Docker): validate in RWX
and locally on a Docker machine, never claim sandbox validation.

### 2.6 The Dagger program (`ci/main.py`) — the portable core

One small typed program, a subcommand per check plus `all`, sharing one
`_base()` that is layered **least-to-most-changing** so Dagger's own cache
mirrors RWX's discipline: toolchain binaries → manifests/lockfile only →
dependency install → full source → run. Copy the shape, adapt the tool:

```python
EXCLUDE = [".git", ".venv", "**/__pycache__", ".pytest_cache", ".context",
           "node_modules", "ci", ".rwx"]  # never upload these: cache-key + size poison

def _base() -> dagger.Container:
    src = dag.host().directory(str(ROOT), exclude=EXCLUDE)
    uv_cache = dag.cache_volume("<repo>-uv")
    seed = _cache_dir()  # CI_CACHE_DIR: RWX tool-cache seed dir, unset locally
    mount_kwargs = {}
    if seed and (seed / "uv-cache").is_dir():
        # Seeds the volume ONLY when empty (fresh engine on the RWX runner);
        # on a dev machine the existing volume wins and this is a no-op.
        mount_kwargs["source"] = dag.host().directory(str(seed / "uv-cache"))
    return (
        dag.container().from_(PYTHON_IMAGE)  # pinned tag/digest, never latest
        .with_file("/usr/local/bin/uv", dag.container().from_(UV_IMAGE).file("/uv"))
        # one with_file copy per fixture binary from the Phase 1 sweep,
        # from its pinned tool image at the SAME version as the RWX task:
        .with_file("/usr/local/bin/cue", dag.container().from_(CUE_IMAGE).file("/usr/bin/cue"))
        .with_env_variable("REQUIRE_CUE", "1")          # fail loud, never silently skip
        .with_env_variable("UV_LINK_MODE", "copy")
        .with_env_variable("UV_PROJECT_ENVIRONMENT", "/opt/venv")
        .with_mounted_cache(UV_CACHE, uv_cache, **mount_kwargs)
        .with_workdir("/src")
        .with_file("/src/pyproject.toml", src.file("pyproject.toml"))  # install layer:
        .with_file("/src/uv.lock", src.file("uv.lock"))                # manifests ONLY
        .with_exec(["uv", "sync", "--frozen", "--no-install-project", "--group", "dev"])
        .with_directory("/src", src)                    # full source last
    )
```

Non-obvious rules, each learned the hard way:

- **The native RWX task and `_base()` must install the same tool versions.**
  Pair every §2.4 fixture-binary task with a `with_file` copy from the same
  pinned version, and set the same `REQUIRE_*` guards in both modes. Parity
  test: run the fixtures with the tool removed — both modes must fail, not skip.
- **Cache volumes:** one stable `cache_volume("<repo>-<tool>")` per package
  manager / build tool (uv, npm/pnpm store, Go mod+build, Cargo registry,
  Gradle, Bazel disk cache…). Volumes make *content-addressed execs* cheap;
  they are not a substitute for the lockfile-only install layer above.
- **Exporting a volume back to RWX:** copy the cache dir to a fresh path in
  the container and `await ctr.directory("/cache-out").export(str(seed / "uv-cache"))`,
  gated on `CI_CACHE_WRITE == "true"` — and run the export **before** checking
  the exit code, so a failing test still leaves a warm cache. Containers may
  leave root-owned files: `chown -R "$(id -u):$(id -g)"` the seed dir before reuse.
- **Exit-code propagation:** `with_exec(..., expect=dagger.ReturnType.ANY)`,
  then `code = await ctr.exit_code()`; print stdout/stderr and
  `raise SystemExit(code)` on failure. A test failure must fail the function,
  the `run.sh` call, and the RWX task — verify with the Phase 4 negative test.
- **Secrets:** `dag.set_secret(name, os.environ[name])` +
  `with_secret_variable(...)`, read from env at the CLI boundary only. Secret
  values are **not** in Dagger's cache key, so a long-running secret-carrying
  exec needs a run-id env (`with_env_variable("RUN_ID", str(time.time_ns()))`)
  or a cached green run replays against rotated credentials. Never bake
  secrets into layers, env literals, argv, or logs. Where repo code itself is
  untrusted (agent/browser work), give only the *proxy* service the real key
  and the work container a dummy key + proxy URL (Appendix A).
- **Services** (Postgres, Redis, browsers): `container.with_exposed_port(p).as_service(args=[...])`
  then `with_service_binding("alias", svc)` on the consumer; services are
  content-addressed, no port conflicts. In the native RWX mode the equivalent
  is `background-processes:` with a `ready-check:` — if a subcommand needs
  services, that usually forces it into Dagger-required class (§2.2); say so.
- **Results/artifacts:** write JUnit/report-log files inside the container,
  `await ctr.file("/results/...").export(...)` to `CI_RESULTS_DIR` (default
  repo root). The native branch writes the same path — Captain reads it either way.
- **No hidden host dependencies:** the program takes the repo as a host
  `Directory` (default: its own root) and must not rely on the caller's
  installed language toolchain beyond `dagger` + `uv` + Docker.
- **Parity:** same function, same args, both places. Differences allowed only
  via env (`CI_CACHE_DIR`, `CI_CACHE_WRITE`, `CI_PYTHON`, secrets) — never
  separate code paths. If RWX needs a behaviour the container doesn't, that's
  a §2.2 reclassification, not an `if os.environ.get("RWX_RUN_ID")` in `main.py`
  (that check belongs in `run.sh` only, and only to pick the *host*).

### 2.7 Parallelism and reporting (Layer B)

- **Shard the final task, share the prep.** `parallel: 4` on the test task +
  Captain partitioning is the reference shape; all shards `use:` the same
  cached `deps`/toolchain tasks, so prep cost is paid once. Pick N from
  measured per-shard time (start with test count ÷ ~2–5 min target shard
  time), not by guessing. Alternatives per `rwx docs pull /docs/parallelism`:
  `parallel: {total: "${{ tasks.x.values.n }}"}`, `parallel.matrix`, values
  parallelism — use matrix when shards differ by OS/toolchain, plain total
  when they are identical slices.
- **Captain** (`rwx/install-captain` package) wraps the suite for partitioning,
  retries and flake reporting:

```yaml
  - key: captain
    call: rwx/install-captain 1.2.0

  - key: pytest
    use: [code, deps, cue, captain]
    filter: [inbox, tests, ci, scripts, pyproject.toml, uv.lock, .rwx]  # sync across pipelines!
    parallel: 4
    timeout: 30m
    run: |
      export REQUIRE_CUE=1 REQUIRE_NODE=1
      pytest_cmd="ci/run.sh test --"
      captain run <suite-name> \
        --command "${pytest_cmd}" \
        --partition-command "${pytest_cmd} {{ testFiles }}" \
        --partition-globs "tests/test_*.py" \
        --retry-command "${pytest_cmd} {{ tests }}" --retries 2 \
        --test-results pytest-results.json --print-summary
```

  The `--partition-command`/`--retry-command` forms are why `run.sh` takes
  args after `--`. Make Captain/upload failures non-fatal off-PR paths where
  a failed upload would discard an otherwise-good test result (and its
  tool-cache layer). No Captain? `parallel:` + `$RWX_PARALLEL_INDEX/TOTAL`
  slicing of the runner is the fallback — pick one, document why.
- **Filters on sharded tasks are load-bearing:** every pipeline whose final
  task reads overlapping source must carry the same filter list, with a
  "keep in sync" comment. When source layout changes, update all of them or
  RWX will replay stale results for the pipeline you missed.

### 2.8 Triggers, gates, secrets

- Preserve triggers and required status-check names exactly; put the stable
  name in `status-checks: {name: …}` on *every* trigger (push and PR alike)
  so branch protection sees one context.
- Init params: string `"true"/"false"` for flags flowing into env; PR →
  impacted/diff mode, push/cron/cli/cache-rebuild → full mode. Empty diff
  (new branch `before-sha` all-zero, CLI runs) must fall back to full —
  guard with `git cat-file -e <base>^{commit}`.
- **Skip/scope gates:** a shared `&skip-gate` alias on the heavy root tasks;
  RWX skips dependents of a skipped task. The gate-reading task itself must
  run on every trigger (a gate that reads a *skipped* task's value is itself
  skipped and silently skips the chain). Err wide on path globs: a false
  positive costs one run, a false negative costs a green-but-untested PR.
  Put gate logic in the YAML, not a repo script a PR can edit to skip itself.
  Diff-based logic needs full-depth history: full clone + a detached
  `--no-local` copy with `origin` rewritten, path exported via `$RWX_ENV`;
  fetch base branches with a `GIT_ASKPASS` helper so tokens never enter argv.
- **Security:** fork PRs never receive secrets — gate secret-carrying tasks
  and triggers on same-repo + trusted author. Vault-exported secrets go
  through `export X="${{ vaults.<vault>.secrets.X }}"` in `run:` (not `env:`,
  which some linters flag), fail fast with `: "${X:?missing}"`, JSON-validate
  structured values before use, and grep logs for values afterwards.
  Pin every installer script/binary by sha256.

Gate 2: write the design note as a `ci/README.md` draft covering: A/B/C
classification, per-subcommand mode (§2.2), subcommand list + args, secrets,
pinned versions (CLI/SDK/engine/toolchain/fixture binaries), and the expected
cache behaviour for: (a) docs-only change, (b) source-only change,
(c) lockfile change, (d) `ci/` change, (e) fixture-tool version bump.

## Phase 3: Implement

1. Scaffold `ci/` as an ordinary program with the pinned SDK as a dependency.
   No module scaffolding. Keep `dagger-io`, the CLI install pin, and the
   engine image pin in lockstep; record where each pin lives.
2. Write the repo runner scripts first (the single implementation both modes
   exec), then `ci/main.py` subcommands one at a time, cheapest check first,
   then `ci/run.sh` with the native branch for eligible subcommands.
3. After each subcommand: run it via Dagger locally if Docker is available
   (`ci/run.sh <sub>`); if not, run it in RWX (Phase 4). Do not claim a
   function works until it has executed somewhere.
4. Add exclude lists (Dagger `EXCLUDE`, RWX `filter`s) so both modes upload
   and key on minimal, intentional inputs.
5. Edit `.rwx/*.yml`: Layer A tasks per §2.4, Layer B per §2.7/2.8, final
   tasks calling `ci/run.sh`. Keep task names branch protection depends on,
   or list every rename in the PR. Preserve outputs/artifacts downstream
   tasks consume. Run `rwx lint .rwx/<file>.yml` after **every** edit.
6. Write `ci/README.md` for humans: prerequisites (Docker, `dagger` version,
   `uv`), one-line commands per subcommand (local Dagger), the native-mode
   explanation + force-Dagger/native overrides (§2.3), how to pass secrets
   locally, what is cached where (the three caches), cache-rebuild trigger,
   and debugging (`dagger` TUI/logs, `rwx logs <task-id>`, `rwx results`).
7. Update `AGENTS.md`/`CLAUDE.md`/`README.md`: CI logic lives in `ci/` +
   runner scripts, how to run it, that Dagger must run in RWX (not Conductor
   sandboxes) from cloud workspaces, and **where every version pin lives** so
   future bumps stay lockstep.

## Phase 4: Validate (evidence, not assertions)

- `rwx lint` passes on every edited `.rwx/*.yml`.
- `rwx run .rwx/<file>.yml --wait --fail-fast` on the working tree (no push
  needed; untracked files are *not* sent — `git add` new files first).
  Iterate with `rwx results` / `rwx logs` until green.
- **Cache matrix (required):** run unchanged twice, then with (a) docs-only,
  (b) one-line source, (c) lockfile, (d) `ci/`-only, (e) fixture-pin edits.
  Report per-task content hit/miss, tool-cache layer used, and wall time
  against Gate 2 expectations. Fix filters/layers until: (a) busts at most
  the final task, (b) busts only final task(s), (c) busts `deps` (starting
  from tool-cache, not from scratch), (d) busts SDK/Dagger tasks but not
  `deps`, (e) busts exactly that tool's task + finals.
- **Cold-cache test:** evict the tool-cache (`rwx vaults tool-caches evict`)
  or run a cache-rebuild and confirm the pipeline still passes from scratch
  and repopulates the cache; note the 48h TTL and that the rebuild trigger
  exists before you rely on it.
- **Mode parity:** for each native-eligible subcommand, run *both* paths on
  the same tree — RWX native (as wired) and `ci/run.sh <sub>` through Dagger
  locally (or force-Dagger on RWX via §2.3) — same pass/fail, same results
  file. Include the missing-fixture-binary case: both fail loud via
  `REQUIRE_*`, neither silently skips.
- **Negative test:** deliberate failing test → pipeline fails with useful
  message + exit code in both modes; revert.
- **Equivalence:** checks executed == Phase 1 inventory. Nothing silently
  dropped; no fixture silently skipping in either mode.
- **Local parity:** on a machine with Docker, `ci/run.sh all` passes from a
  clean clone with no RWX env. If you cannot run this here, say so explicitly
  and document the exact command for the human. Do not claim it was verified.
- **Secrets audit:** grep run logs + config for token values; confirm none
  printed, logged, or committed. Confirm fork-PR runs got no secrets.

## Phase 5: Deliver

Open a PR following the repo's PR conventions (run any required review
tooling and fix all findings first). The description must include:

- The A/B/C classification table, per-subcommand mode (§2.2), and the caching
  setup as applied: content-cache `filter`s, tool-cache names + vault +
  cache-rebuild trigger, Dagger volume seeding — with measurements.
- Before/after pipeline wall time and the Phase 4 cache matrix (scenario ×
  task: hit/miss, tool-cache layer, time), including the cold-cache run.
- Mode-parity evidence: both paths run on the same tree, missing-fixture case.
- Local usage (`ci/README.md` link) and exact commands to reproduce CI locally.
- Renamed/removed tasks, secret/env changes, every version pin and where it
  lives, known limitations (Docker requirement locally, 48h tool-cache TTL,
  cold Dagger cache on first run).
- What you could not verify and why — explicitly, per item.

## Guardrails

- Never print, log, or commit tokens. Use the RWX token for the repo's owning
  org; switch tokens on not-found/unauthorized.
- Do not delete the old pipeline logic until the new one is green in RWX;
  remove dead code in the same PR once it is.
- Don't over-migrate: pure orchestration, deploys, and no-local-value tasks
  stay in RWX (Layer B). Don't force Dagger-required subcommands native, and
  don't force native-eligible ones through a container in the cloud either —
  that forfeits the cache/sharding win this prompt exists for.
- Don't invent flags or YAML keys. If docs don't confirm it, test it or ask.
- If the repo has no tests/build worth containerizing, or Dagger can't be
  supported by the runner, stop and report with evidence instead of forcing it.
- Prefer small, reviewable commits: scaffold → runner script → one subcommand
  (both modes) → RWX wiring → docs.

## Final report format

1. What changed (files, one line each).
2. Pipeline shape (DAG sketch), per-subcommand mode, where Dagger is invoked.
3. Cache results table (scenario × task: hit/miss, tool-cache, time) + cold run.
4. How to run locally (both modes + overrides).
5. Unverified items and risks.
6. PR link.

---

## Appendix A: Reference implementation — linear-inbox (worked, measured)

`elviskahoro/linear-inbox` runs this architecture; mirror its shape, not its
repo-specific details. Key files: `.rwx/tests.yml`, `.rwx/integration.yml`,
`.rwx/packages/dagger.yml`, `ci/run.sh`, `ci/main.py`, `ci/README.md`,
`scripts/run_pytest.py`. The native pytest path landed in commit
`bc7e8ec` ("Run pytest natively on RWX in 4 Captain shards (#690)") after the
pure-Dagger version rebuilt its environment in-container on one node (272s).

**DAG (tests.yml, native mode)**

```
code (git/clone) ─┬─► uv-install (local package)
python (python/install 3.14.7) ─┐
code+uv+python ─► deps  [filter: pyproject.toml, uv.lock ONLY]
                  venv OUTSIDE workspace: UV_PROJECT_ENVIRONMENT=$HOME/venv,
                  UV_LINK_MODE=copy; exports PATH + VENV_DIR via $RWX_ENV
cue 0.17.1 (sha256-pinned tarball task, no use:) ─► PATH
captain (rwx/install-captain)
final pytest: use [code, deps, cue, captain], filter = full source globs
  (kept in sync with integration.yml/frontend.yml by comment), parallel: 4,
  timeout 30m ─► captain run … --command "ci/run.sh test --" …
  └─ ci/run.sh detects RWX_RUN_ID + VENV_DIR → exec python scripts/run_pytest.py
     (NO Dagger, NO docker:, NO second uv sync — shards share cached deps)
```

**DAG (Dagger-required pipelines, e.g. integration.yml)**

```
code ─► uv-install ─► dagger (call packages/dagger.yml: cli-install sha256-pinned
  0.21.8 + sdk-install filtered to ci/pyproject.toml+ci/uv.lock exporting
  CI_PYTHON + engine-warm docker:preserve-data pre-pull)
     + scope gate (cache: false on the live-API task: never replay)
final: docker: true, timeout raised ─► ci/run.sh <sub> ─► dagger run $CI_PYTHON ci/main.py
```

**Patterns worth copying**

- **`ci/run.sh` dual-mode dispatch (§2.3)** — detection by `VENV_DIR` presence
  + `RWX_RUN_ID`, native branch execs the same `scripts/run_pytest.py` the
  Dagger container execs at `/opt/venv/bin/python … --report-log=/results/…`.
- **Fixture binaries as RWX tasks:** cue is a standalone sha256-pinned task
  exporting PATH; in Dagger `_base()` copies the same-version cue (and uv,
  node) from pinned tool images via `with_file`, and sets `REQUIRE_CUE=1
  REQUIRE_NODE=1` in both modes so fixtures fail loud instead of skipping.
- **`_base()` layering (§2.6):** host directory with a long `EXCLUDE` list
  (`.git`, `.venv`, `web/.web`, `node_modules`, `ci`, `.rwx`, `.context`…),
  manifests-only install layer into `/opt/venv` with a `cache_volume` mounted
  at the uv cache, full source mounted last. `CI_CACHE_DIR` seeds the volume
  (`source=`) only when present; `_export_cache` writes it back only under
  `CI_CACHE_WRITE=true`. (In linear-inbox the uv-cache seed/export hooks exist
  but are not yet wired to an RWX tool-cache — wiring them is §2.5's job in
  new migrations; deps-level tool-cache in §2.4 is the higher-value cache.)
- **Exit codes:** `with_exec(expect=ReturnType.ANY)` in container, export the
  results file first, then `exit_code()` → print output → `SystemExit(code)`.
- **Secret-proxy isolation** (unsubscribe agent): a Dagger proxy *service*
  container holds the real API key (bounded model, buffered SSE with a size
  limit); the Browser Use container gets a dummy key + proxy URL. Use this
  shape whenever untrusted/repo code runs near a credential.
- **Status-check naming:** `status-checks: {name: pytest}` on both push and PR
  triggers so trunk-merge batch refs report the identical required context.
- **A sort-order assertion bug survived for months because it was always
  skipped under Dagger** (bc7e8ec fixed it while enabling native mode) —
  the Phase 1 fixture sweep + REQUIRE_* guards exist to catch exactly this.

## Appendix B: Pitfalls checklist (all hit in production somewhere)

- [ ] Install/toolchain task `use:`s the checkout → new key every commit, never hits.
- [ ] Venv/store inside the workspace → key-visible, huge, and hardlink failures
      across filesystems; keep stores outside, `UV_LINK_MODE=copy` (uv) or equivalent.
- [ ] No `docker:` key on a Dagger task → "Cannot connect to the Docker daemon".
      `docker: preserve-data` only for the engine pre-pull; `docker: true` for real work.
- [ ] Default 10m timeout kills a cold-but-passing run → raise `timeout:` on finals.
- [ ] Tool-cache TTL assumed rolling → it is 48h from creation/reset; writes don't
      extend it. Add `on.cache-rebuild` targeting prep/final tasks, no side effects.
- [ ] Writing the tool-cache on every PR → minutes of upload for nothing, and
      PR-poisoned layers. Vault unlocked only by protected branch; gate big
      exports with `CI_CACHE_WRITE=true` on main/rebuild runs only.
- [ ] CLI/SDK/engine version skew (e.g. CLI 0.21.8 with a newer SDK) → confusing
      runtime errors. One pin line, recorded at every site; checksum the CLI tarball.
- [ ] `run.dir` in a task key: any `.rwx/` change busts tasks that reference it —
      keep package tasks' own `filter`s tight to compensate.
- [ ] Gate task reading a skipped task's value → itself skipped, chain silently
      skipped. Gates read values only from tasks that run on every trigger.
- [ ] Empty/all-zero diff base on new branches or CLI runs → everything skipped.
      Fall back to full mode when `git cat-file -e <base>^{commit}` fails.
- [ ] Secret in Dagger cache key gap → cached green replays after rotation;
      secret-carrying long execs need a run-id env. Secrets never in argv/logs.
- [ ] Container leaves root-owned files in an exported cache dir → next run
      can't write; `chown -R "$(id -u):$(id -g)"` before reuse.
- [ ] Filter lists drift between pipelines that share source → stale replays on
      the pipeline you forgot. Sync comment + Phase 4 matrix catches it.
- [ ] Claiming local/native parity without running both modes — including the
      missing-fixture-binary case. Unverified stays labelled unverified.
- [ ] Validating Dagger in a Conductor cloud sandbox — impossible (no Docker).
      Use `rwx run` on RWX and a Docker machine locally.
