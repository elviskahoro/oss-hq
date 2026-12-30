---
name: conductor-startup-script
description: Use when provisioning a Conductor cloud workspace with scripts/conductor-startup-script-cloud.sh, pasting it into another repo's setup field, setting its env vars (RWX_ACCESS_TOKEN), bumping a pin, or diagnosing a workspace that came up missing rwx/infisical/resend/railway/entire/uv. Code-dev tools (roborev, pytest, ruff, pyright, reflex) are not provisioned; they run on RWX.
---

# The Conductor startup script

`scripts/conductor-startup-script-cloud.sh` is the single provisioning script for every repo's cloud workspaces. It installs only the CLIs agents call directly (pinned, checksum-verified): rwx (plus token validation), infisical, resend, railway, hookdeck, sentry-cli (Sentry; auth via `SENTRY_AUTH_TOKEN` in the environment, org `sanhedrin-tech` via `--org` or `SENTRY_ORG`; the token is never read or printed by the script), hotdata (Hotdata CLI, binary only; auth via `HOTDATA_API_KEY` in the environment), gh (GitHub CLI; auth via `GH_TOKEN`/`GITHUB_TOKEN` in the environment, validated by the `gh-auth` stage, never read or printed by the script), the dnf base tools jq/ripgrep/git-lfs on the AL2023 class (SKIP elsewhere), wrangler (Cloudflare; npm, WARNs without Node >= 22.12), siggy (Statsig CLI [`@statsig/siggy`](https://docs.statsig.com/statsigcli/introduction); npm, WARNs without Node >= 22.12; API keys via `siggy config`, not provisioned here), entire (with `git-remote-entire`), beacon (local session capture, see below), uv, and oz (Warp's agent CLI: the pinned `oz-stable` `.deb` from `releases.warp.dev`, unpacked without root into `/opt/warpdotdev` or `~/.local/opt/warpdotdev`; amd64 packages are zstd, so the unpack reruns under `uv` with a pinned `zstandard` wheel; macOS SKIPs, use `brew install --cask oz`), plus `gtm-linear`/`gtm-attio` (uv pip, version floors, not checksum-pinned; SKIP without uv/sudo), plus Python 3.13 on the AL2023 sandbox class (its system python3 is 3.9; 3.13 is installed alongside it via dnf). Every stage failure is fatal: a missing CLI fails setup loudly (after all stages report). Code-dev tooling runs as RWX tasks (issue #185); see "Where the moved tools run".

For snapshot-build 403s or paste failures, use `conductor-cloud-startup-script-debugging`. To run the container test, use `run-startup-script-tests`.

## Where fixes land: here, never in the consuming repo

- This repo runs the script from its committed `.conductor/settings.toml`.
- Every other repo (gtm-sdk included) gets the script only because an operator pasted it into that repo's Conductor setup field. Conductor has no API for that field, so pasting is the only way in.
- gtm-sdk deliberately has no provisioning of its own (gtm-sdk#944 removed it). Never add a setup script there.
- A workspace that comes up missing tools is always a problem on this side of the paste: the pasted copy is stale, or an env var is unset. Fix it here, then re-paste or set the variable.

Diagnosing a sick pasted workspace:

| Symptom | Cause |
| --- | --- |
| Nothing resolves (`rwx`, `infisical`, …) | The paste is missing or stale. Re-paste the current script. |
| Tools exist in `~/.local/bin` but don't resolve (no-sudo class, e.g. Linear sandboxes: no `sudo` binary, `/usr/local/bin` unwritable) | Fallback installs landed off PATH. The script persists `~/.local/bin` in `~/.bashrc`/`~/.profile` (interactive shells); non-interactive harnesses sourcing neither must export it in the setup wrapper. Verify with `ls ~/.local/bin` + `grep 'tools landed' ~/.conductor-setup.log`. |
| `rwx` resolves but is unauthenticated | `RWX_ACCESS_TOKEN` is unset or invalid (a WARN/FAIL row). |
| `pytest`/`ruff`/`roborev` missing | By design: run them on RWX. |

Paste-safety: the file must contain no triple double quotes and no backslash line continuations, because Conductor's TOML serialization breaks on them. `scripts/validate-pins.sh` enforces this in CI.

## Environment variables

Set these in the repo's Conductor environment variables, never inline in the script. `.env.cloud` is a template you can fill in and copy over.

The script exports `GIT_LFS_SKIP_SMUDGE=1` at startup so later git operations (submodules, `skills-sync`-style clones inside setup) do not fail when an org's Git LFS budget is exhausted. That export does **not** cover Cloud Computer **build** clones of repositories listed under **Settings → Cloud computer**; those run before the install script. If a build log shows `smudge filter lfs failed` or `exceeded its LFS budget` on `git clone`, see `conductor-cloud-startup-script-debugging` (symptom 4).

- `RWX_ACCESS_TOKEN`: validated before it's written atomically to `~/.config/rwx/accesstoken`, so a bad token never overwrites a good one.
- `GH_TOKEN` (or `GITHUB_TOKEN`): read by `gh` itself; the `gh-auth` stage only validates it with `gh auth status` (WARN when unset/rejected). This repo's `.env.cloud` already carries `GH_TOKEN`.
- `GTM_SDK_GITHUB_TOKEN`: optional when `GH_TOKEN`/`GITHUB_TOKEN` is already set with read access to `elviskahoro/gtm-sdk`. In a repository whose locked Python project references `gtm-sdk` (git lock or `gtm-sdk/cli` submodule), the startup script resolves a token in order: `GTM_SDK_GITHUB_TOKEN`, `GH_TOKEN`, `GITHUB_TOKEN`, then `gh auth token` from an existing gh login. Git receives it only through a temporary credential helper or `scripts/gtm-sdk-git-credential-helper.sh`; nothing is persisted. **Mise consumers:** Conductor runs `mise deps install` before the pasted bootstrap task, so git fetches there are unauthenticated unless the consuming repo wires the committed helper into `.mise.toml` `[env]` (see below). A successful `gtm-sdk-deps` retry may still leave an earlier `mise deps install` failure on the preparation summary; verify end-to-end after setting tokens.

### Mise repos with private git Python deps

Copy `scripts/gtm-sdk-git-credential-helper.sh` from this repo into the consuming repo (same relative path is fine). In `.mise.toml`, point Git at it and set `GTM_SDK_GITHUB_TOKEN` or `GH_TOKEN` in Conductor workspace env vars:

```toml
[env]
GIT_CONFIG_COUNT = "3"
GIT_CONFIG_KEY_0 = "credential.helper"
GIT_CONFIG_VALUE_0 = ""
GIT_CONFIG_KEY_1 = "credential.helper"
GIT_CONFIG_VALUE_1 = "{{ config_root }}/scripts/gtm-sdk-git-credential-helper.sh"
GIT_CONFIG_KEY_2 = "credential.useHttpPath"
GIT_CONFIG_VALUE_2 = "true"
```

(`config_root` is mise's project root; adjust the helper path if you place the file elsewhere.)

## Where the moved tools run

| Tool | Command |
| --- | --- |
| roborev | `rwx run .rwx/roborev.yml --wait` (needs secret `AI_GATEWAY_API_KEY`; pins live in that file) |
| pytest and prompt drift | `rwx run .rwx/test-prompts.yml --wait --fail-fast` (every PR) |
| startup script, pins, container test | `rwx run .rwx/conductor-startup-script-cloud.yml --wait --fail-fast` (PRs only when startup-related paths change per `github/compare` in that file; always on `main`) |
| lint, type check, format (trunk, ruff, pyright, pyrefly) | trunk runs inside RWX tasks, never as a local launcher |
| one-off commands | `rwx sandbox exec -- <cmd>` |

Also in this repo: `.conductor/settings.toml` calls the script with no flags; `STARTUP_BEST_EFFORT`, `STARTUP_PY_DEV_TOOLS`, `ROBOREV_AGENT`, `ROBOREV_MODEL` and the sandbox's `AI_GATEWAY_API_KEY` are gone.

## Entire

`entire` and `git-remote-entire` land on PATH, and the `entire-auth` stage logs in: it sets `ENTIRE_TOKEN_STORE=file` (no keyring in sandboxes) and maps the repo owner's injected `ENTIRE_TOKEN_<OWNER>` to `ENTIRE_TOKEN`, validates it with `entire auth status`, and persists both to `~/.config/entire/env` (0600, sourced from `~/.bashrc`). A missing or rejected token is a WARN, not a failure; `entire-device-login` is the fallback. Needs entire >= 0.14 for `ent_svc_` service-account secrets (the stage installs the latest). Enable only private repos: checkpoints upload agent transcripts on push, so never enable a public repo such as oss-hq. The script never runs `entire enable`, because that writes `.entire/settings.json` plus agent hook files, and committing those is a per-repo decision. To enable a repo, run `entire enable --agent <agent>` once and commit `.entire/settings.json` and `.entire/.gitignore`. For headless login, see `entire-device-login`.

Useful read-only queries: `entire status`, `entire checkpoint list`, `entire trail list --project gh/<owner>/<repo>`, `entire trail show <trail>`, `entire review --list`.

## Beacon

`beacon` ([asymptote-labs/agent-beacon](https://github.com/asymptote-labs/agent-beacon)) captures agent session history. The `beacon` stage installs the latest linux tarball (`beacon`, `beacon-vector`, `beacon-otelcol`, `beacon-hooks`) verified against the release `checksums.txt`; `BEACON_PIN` is only the lookup-failure fallback. `beacon-setup` calls `beacon_ensure_collector_install` (install or `beacon endpoint repair --user --service none` when `~/.beacon/endpoint/config.json` exists and `beacon endpoint doctor --user` fails; repair/install run under `setsid` so the supervised collector outlives the setup script), then `beacon_cursor_ensure_hook` (`beacon endpoint hooks install --harness cursor` when status shows hooks missing; Conductor agents are Cursor), then `beacon endpoint test-event`. On sandboxes whose PID 1 is not systemd, the collector uses Beacon's supervised backend (`--service none`; nothing restarts it at boot). `beacon_collector_watchdog_ensure` then starts `~/.beacon/endpoint/collector-watchdog.sh`, a detached loop that runs repair when doctor fails—this covers workspace **resume** (Conductor does **not** re-run setup on resume; provisioning runs on **create** only). Optional forwarding to your own OTLP backend (not Beacon Cloud): set `BEACON_OTLP_ENDPOINT` (grpc `host:port`, or a base URL with `BEACON_OTLP_PROTOCOL=http/protobuf`) and optionally `BEACON_OTLP_HEADERS` (newline-separated `name=value`, e.g. an auth header; passed via a 0600 temp file, never argv); unset means local-only. Axiom (dataset `beacon-logs`; Axiom OTel datasets are typed per signal, so `beacon` does not exist and 404s every export; metrics/traces would need `beacon-metrics`/`beacon-traces`, which one exporter cannot target, so their `Dropping data` lines in `~/.beacon/endpoint/collector.out` are accepted noise; setup WARNs when the named dataset returns 404): `BEACON_OTLP_ENDPOINT=https://api.axiom.co`, `BEACON_OTLP_PROTOCOL=http/protobuf`, `BEACON_OTLP_HEADERS` set to the two lines `Authorization=Bearer <xaat token>` and `X-Axiom-Dataset=beacon-logs`; set them in the workspace environment, never in the repo. All failures are WARN. Events land in `~/.beacon/endpoint/logs/runtime.jsonl`; diagnose with `beacon endpoint doctor`. The script never runs `beacon login`, `endpoint connect` or `skills install`: Beacon Cloud needs a browser sign-in and uploads transcripts (never connect a public repo such as oss-hq). Test: `rwx sandbox exec -- bash scripts/beacon-install-test.sh`.

## Statsig CLI

`siggy` talks to the [Statsig Console API](https://docs.statsig.com/console-api/introduction) for gates, experiments, dynamic configs, and segments. The startup script installs the binary only; operators or agents authenticate after install with keys from [Statsig Console → Settings → Keys & Environments](https://console.statsig.com/settings): `siggy config -c <console-api-key>` and `siggy config -k <client-api-key>`. Prefer Infisical or workspace env vars when scripting (same posture as other secrets); the script never reads or stores those keys.

## uv and Python

- `uv` (and `uvx`) is the pinned release binary, installed in `/usr/local/bin`, with a `~/.local/bin` fallback when sudo isn't available. The Flox manifests' uv only exists inside an activation, so it doesn't count.
- Python 3.13 goes in alongside the system 3.9 and shadows only PATH lookups (`/usr/local/bin/python3`); dnf's absolute shebang keeps using 3.9. The container test asserts this.

## Pins

Pins live in the script's pins block. Always read the current values there, never from docs.

- A uv bump must change three things together: the startup script, `envs/prebuilt`, and `envs/floxhub-provision` (and their locks). `scripts/validate-pins.sh` cross-checks them.
- resend: `RESEND_PIN` plus per-platform sha256s from the release's `checksums.txt`; `validate-pins.sh` checks the shape.
- railway: `RAILWAY_PIN` plus per-platform sha256s from the release asset digests (`gh release view v<pin> -R railwayapp/cli --json assets`); `validate-pins.sh` checks the shape.
- sentry-cli: `SENTRY_CLI_PIN` plus per-platform sha256s from `gh release view <pin> -R getsentry/sentry-cli --json assets` (tag has no `v`; assets are bare binaries).
- hookdeck: `HOOKDECK_PIN` plus per-platform sha256s from the release asset digests (`hookdeck/hookdeck-cli`). wrangler: `WRANGLER_PIN`, an npm version. siggy: `SIGGY_PIN` (`@statsig/siggy` on npm; bump with `npm view @statsig/siggy version`). `validate-pins.sh` checks all three npm pins.
- hotdata: `HOTDATA_PIN` plus per-platform sha256s from the release asset digests (`gh release view v<pin> -R hotdata-dev/hotdata-cli --json assets`); `validate-pins.sh` checks the shape. Install docs: https://www.hotdata.dev/docs/cli-reference.
- gh: `GH_PIN` plus per-platform sha256s from the release asset digests (`gh release view v<pin> -R cli/cli --json assets`); linux ships `.tar.gz`, macOS `.zip`. `validate-pins.sh` checks the shape.
- roborev's pin lives in `.rwx/roborev.yml` and must match the two Flox manifests (`validate-pins.sh`).
- A working uv is reused as-is on re-runs, so a `UV_PIN` bump applies to fresh installs.
- Entire: not pinned. The latest release is resolved at install time and verified against its `checksums.txt`; an older installed `entire` is upgraded. `ENTIRE_PIN` is only the fallback when the lookup fails (summary shows WARN); bump it occasionally. `ENTIRE_NO_AUTO_UPDATE=1` is set for the stage.

## Deferred stages (issue #40): proven, not wired in yet

| Stage | Executable reference |
| --- | --- |
| Flox bootstrap on Linux (dnf rpm, `/dev/fd`, hand-started `nix-daemon`, `~/.bashrc` self-heal) | `scripts/sandbox-test.sh` Stage 1; `FLOX_BOOTSTRAP_CMD` in `scripts/dagger_provision_test.py` |
| FloxHub token → `FLOX_FLOXHUB_TOKEN` | `scripts/floxhub-provision.sh` (see `floxhub-auth`) |
| Activate the host repo's committed Flox env | `FLOXHUB_ACTIVATE_DIR=<repo> bash scripts/floxhub-provision.sh` |

Until these are wired in, run the helpers by hand after the startup script.
