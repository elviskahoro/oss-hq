---
name: rwx
description: "Use when working with RWX: creating or modifying a `.rwx/` run definition, validating a change against remote CI with the RWX CLI (rwx run --wait, rwx results, rwx logs, rwx artifacts) so a pull request has a passing build before review, checking why CI is red or what is failing on a branch, or running tests in an RWX sandbox, or authenticating the RWX CLI (access tokens, `rwx whoami`, which workspace a token belongs to)."
---

# RWX: pull requests from agents with passing builds

Sources: the [rwx-cloud/skills](https://github.com/rwx-cloud/skills) `rwx` skill (MIT, v0.2.0), [Truly continuous integration](https://www.rwx.com/blog/ensuring-pull-requests-from-agents-have-passing-builds) (Jordan Sanders, 2026-01-21). Requires RWX CLI 3.0.0 or newer. See also [RWX logs](https://www.rwx.com/blog/rwx-logs) (Jason Robinaugh, 2026-01-07) and [Build container images](https://www.rwx.com/docs/guides/build-container-images), [RWX Sandboxes](https://www.rwx.com/blog/rwx-sandboxes), and the [calculator-demo `claude.yml`](https://github.com/rwx-cloud/calculator-demo/blob/main/.rwx/claude.yml).

Reviewers don't want agent PRs without a green build, and agents often can't run the full suite locally. RWX lets the agent iterate against remote, parallelized CI until it passes, with no commit or push per attempt.

## Official RWX agent skills

Install or refresh the upstream skills (this repo vendors copies under `.agents/skills/` and pins them in `skills-lock.json`):

```bash
npx skills add rwx-cloud/skills -y          # rwx, migrate-from-gha, review-gha-migration
npx skills update rwx migrate-from-gha review-gha-migration -p -y
```

Use [`migrate-from-gha`](../migrate-from-gha/SKILL.md) and [`review-gha-migration`](../review-gha-migration/SKILL.md) when translating GitHub Actions; query docs with `rwx docs search` / `rwx docs pull` (Bash, not WebFetch).

## Linking to the RWX UI

The `rwx` CLI prints no URLs for vaults. When the user asks for a link, build it from the org name in `rwx whoami`; never guess other paths or send them to `cloud.rwx.com/vaults`.

- Vault list: `https://cloud.rwx.com/<org>/vaults`.
- One vault: `https://cloud.rwx.com/<org>/vaults/<vault-id>/secrets` (confirmed; e.g. `https://cloud.rwx.com/elviskahoro/vaults/bd9664d9-9fe6-4c12-974a-b89ab65127e7/secrets`). Get the ID with `rwx vaults show <name>`; I have not checked other tabs such as vars or access.
- UI-only steps (attaching a GitHub app to a vault) happen there.

## Authentication

The CLI reads a token from, in order: `--access-token`, `$RWX_ACCESS_TOKEN`, then `~/.config/rwx/accesstoken` (what `rwx login` writes). Check which one is active, and who it is:

```bash
rwx whoami          # token kind, organization, user
```

In Conductor cloud workspaces the startup script validates `RWX_ACCESS_TOKEN` and persists it to `~/.config/rwx/accesstoken` (see [`conductor-startup-script`](../conductor-startup-script/SKILL.md)). If `command -v rwx` fails, run [`environment-preflight`](../environment-preflight/SKILL.md) before concluding `rwx` is missing (`~/.local/bin` is a common install path). If `rwx whoami` fails after `rwx` resolves, run `rwx login` in a terminal or set `RWX_ACCESS_TOKEN` in the workspace's environment variables and re-run setup.

### One token per RWX workspace

Env vars named `RWX_ACCESS_TOKEN_<SUFFIX>` or `RWC_ACCESS_TOKEN_<SUFFIX>` may also be injected, each scoped to one RWX organization (`<SUFFIX>` is the uppercased org/owner name). The CLI doesn't read these names, so export the right one under `RWX_ACCESS_TOKEN`. List names without values:

```bash
env | grep -E '^RW[XC]_ACCESS_TOKEN_.' | cut -d= -f1
```

Pick the token whose suffix matches the repo owner. `export` lasts for the whole shell session, so re-run this (or `unset RWX_ACCESS_TOKEN`) when you switch repos or organizations:

```bash
OWNER=$(git remote get-url origin | sed -E 's#.*[:/]([^/]+)/[^/]+(\.git)?$#\1#' | tr a-z A-Z)
TOKEN="$(printenv "RWX_ACCESS_TOKEN_$OWNER" || printenv "RWC_ACCESS_TOKEN_$OWNER")"
[ -n "$TOKEN" ] && export RWX_ACCESS_TOKEN="$TOKEN"   # an empty export would shadow ~/.config/rwx/accesstoken
rwx whoami
```

The cloud startup script does this automatically when `RWX_ACCESS_TOKEN` is unset (owner from `origin`, token persisted to `~/.config/rwx/accesstoken`), so `rwx whoami` should work in a fresh workspace; run the snippet manually only when switching orgs. A 403 means the token is unset or for the wrong org. If `rwx run` returns 403 when only `RWX_ACCESS_TOKEN_<OWNER>` vars are injected, the token is unset or belongs to the wrong org; re-run the snippet above.

A run, task, or log ID only resolves under the organization that owns it. On not-found or unauthorized, switch tokens. Never print, log, or commit a token value.

## Writing and validating run definitions

Don't write `.rwx/*.yml` from memory. Pull the reference and read all of it without truncating:

```bash
rwx docs pull /migrating/rwx-reference
rwx docs search "<query>"          # for anything the reference doesn't cover, then rwx docs pull the hit
rwx lint .rwx/<name>.yml           # validate before running
```

`rwx run` doesn't need a commit or push, even when the definition references a commit SHA: RWX patches the git clone with your local contents.

## Running CI on your working tree

`rwx run` sends a git patch with the run, so no commit or push is needed:

- Base: the closest ancestor of local `HEAD` that is already on `origin`. `event.git.sha` resolves to it.
- Patch on top: unpushed commits, staged and unstaged changes, untracked files. Anything in `.gitignore` is excluded. Git LFS changes error out; commit and push those first.
- `RWX_DISABLE_GIT_PATCH=1` turns patching off.

```bash
rwx run .rwx/ci.yml --wait --fail-fast             # run on the working tree, stop at first failure
rwx run .rwx/ci.yml --target <task-key> --wait     # one task and its dependencies (repeatable)
rwx run .rwx/ci.yml --init key=value --title "wip" # init params, run title
```

For the patch to apply, `git/clone` takes `ref: ${{ init.commit-sha }}` and the `cli` trigger sets `commit-sha: ${{ event.git.sha }}`. A cli-dispatched run starts with an empty workspace, so the definition must clone the repo itself (see the header of `.rwx/gtm-903-consume-published-image.yml`). Edits to `.rwx` files are picked up locally.

Tests run here, not locally: Conductor sandboxes have no pytest, so `python3 -m pytest` fails with `No module named pytest`. Don't install it or skip verification. After exporting the owner's token as `RWX_ACCESS_TOKEN`, run e.g. `rwx run .rwx/test-prompts.yml --wait --fail-fast` (runs the pytest suite and the prompts-drift check); on failure use `rwx logs <task-id>`.

## Checking CI status

On an open PR, watch checks with `gh pr checks <n> --watch --fail-fast` after each push. **Fail-fast** means stop watching as soon as any check reports `fail` — fix that check (do not keep waiting for pytest, integration, or other slow jobs on a commit that is already red on lint/trunk). Polling without `--watch` is fine only if you stop the moment a required check fails; long `sleep` loops while checks are already red is an anti-pattern.

To see what is failing on the current or a given branch, start with `rwx results -h`, then `rwx logs` for the failing task. Parse the run id from the GitHub check URL or `gh pr checks` output, then `rwx logs <run-id>` (or `rwx results <run-id>` to find the failing task key). For Trunk lint (`RWX: lint`), local `trunk check` on changed files is often faster.

After pushing a fix, canceling in-flight runs on a superseded SHA is best-effort: `rwx runs list --branch <branch>` and `rwx runs cancel <run-id>` for old in-progress runs (definitions with `on-overflow: cancel-running` also cancel stale runs when a new push starts).

Always fix every other failing CI/CD check first. Never wait on Pullfrog: its result is reset on every push, so waiting on it is wasted. Fix the other failures, push, and let Pullfrog re-run against the final state.

## PR path gates (`github/compare`)

RWX has no native `paths:` on `pull_request` triggers ([event triggers](https://www.rwx.com/docs/event-triggers)). Gate expensive tasks with the [`github/compare`](https://www.rwx.com/docs/packages/github/compare) package: `base-ref` / `head-ref` from the PR, newline-separated `patterns`, then `if: ${{ tasks.<key>.values.has-changes == 'true' }}` on downstream tasks.

In oss-hq, **prompt-only PRs** (e.g. `prompts/conductor/*.md` and the reinstalled `.conductor/settings.toml`) must not run the amazonlinux **container-test** — that belongs in `.rwx/conductor-startup-script-cloud.yml` only when **startup** paths change. Prompt drift is already enforced on every PR by `.rwx/test-prompts.yml` (`install-conductor-prompts.py --check`). Split compares when one workflow mixes slow integration tests with fast lint: e.g. `startup-relevant` (provisioning script, pins, container-test) vs `prompt-tooling-relevant` (`scripts/conductor-prompts/**`, `install-conductor-prompts.py`). `main` pushes still set `init.always: "true"` to run the full matrix.

## Migrating from GitHub Actions

Use the [`migrate-from-gha`](../migrate-from-gha/SKILL.md) skill, then [`review-gha-migration`](../review-gha-migration/SKILL.md).

## Commands

- `rwx run --wait` starts a run and blocks until it finishes. Use it as the agent's validation step.
- `rwx results [run-id]` shows what happened in a run; with no ID it uses the current branch (`--branch`, `--commit`, `--repo`, `--wait`).
- `rwx runs list` lists runs (`--mine`, `--branch`, `--result-status failed`, `--limit`); `rwx runs cancel <run-id>` stops an in-progress run on a superseded SHA after a fix push.
- `rwx logs <task-id>` or `rwx logs <run-id> --task <key> --output DIR` downloads task logs.
- `rwx lint .rwx/<name>.yml` validates a run definition (`--fix` applies available fixes). Run it after every edit to `.rwx/*.yml`.
- `rwx docs search "<query>"` / `rwx docs pull <path>` read the docs. Use Bash for these, not WebFetch.
- `rwx artifacts list|download` fetches artifacts a run produced.
- Most commands accept `--format json` for programmatic parsing (`--json` is a shorthand); on `rwx logs`, `--output` is a download path, not a format. Confirm with `rwx <command> --help`.

## Loop

1. Make a change; `rwx lint` any edited `.rwx/*.yml`.
2. `rwx run --wait` (add `--format json` if parsing).
3. On failure, use `rwx results`, then `rwx logs` / `rwx artifacts` for the failing task, fix, and go to 2.
4. Open the PR only once the run is green.

## Sandboxes (inner loop)

RWX sandboxes are persistent cloud environments built from the same run definitions as CI. The agent stays local (your config, tools, oversight) while execution is offloaded. Local changes sync up before each command and back down after. Content-based caching snapshots automatically, so there are no Docker/OCI images to maintain. Each agent gets its own sandbox, so parallel agents and git worktrees don't need per-worktree local setup. They also work when the agent runs somewhere without a dev environment (e.g. Claude Code on the web).

```bash
rwx sandbox init                  # creates .rwx/sandbox.yml from a starter template
rwx sandbox exec -- npm test      # run a command; the sandbox persists between calls
rwx run .rwx/ci.yml --wait        # outer loop: full CI
```

`.rwx/sandbox.yml` in the article's example (`rwx-cloud/sandbox-example`): `on.cli.init.commit-sha` set from `${{ event.git.sha }}`; base `ubuntu:24.04` with `rwx/base` 1.0.3; a `code` task calling `git/clone` (`preserve-git-dir: true`, `repository`, `ref: ${{ init.commit-sha }}`, `github-token: ${{ github.token }}`); and a `sandbox` task that uses `code` and runs `rwx-sandbox`. Customize it for your project, and make sure repo access is configured.

This repo's `.rwx/sandbox.yml` is already set up: it clones oss-hq, installs Node 22 into `$HOME/node` (cached, PATH exported through `$RWX_ENV/PATH`) and injects `SKILLS_SYNC_TOKEN_<OWNER>` from the per-owner GitHub Apps in the `skills-sync` vault (`rwx-<owner>-skills-sync`), so `npx skills` and `scripts/skills-sync.sh` run with no setup. Measured: first start ~10s, then ~1s per `exec`.

Gotchas learned: `rwx sandbox exec -- <cmd>` runs a program, not a shell line, so wrap pipelines in `bash -c '...'`; edits sync up and down automatically, so test uncommitted script changes with `rwx sandbox exec -- bash -c 'scripts/skills-sync.sh owner/repo --dry-run'`; use `rwx sandbox exec --reset` after changing `sandbox.yml`. Use it instead of one-off `rwx run` debug definitions (each of those costs a full container start and a log download).

Agent workflow: iterate with `rwx sandbox exec -- <targeted tests>`, then run only roborev (`rwx run .rwx/roborev.yml --wait`) before pushing; full CI runs on the PR and is watched after the push with `gh pr checks <n> --watch --fail-fast` (see `prompts/conductor/create-pr.md` Step 13). Installing the [RWX skill](https://www.rwx.com/docs/ai) teaches agents to do this, or instruct it explicitly. The "seconds to start" claim is the vendor's own, and sync timing is worth testing in your workflow.

## Pulling full logs

Test results are semantic output in the RWX UI, and the RWX MCP server surfaces failed tests to agents. Use full logs when you need stack traces or print/trace output.

- `rwx logs <taskId>` downloads a task's logs (CLI 2.3.0+). Take the task ID from the RWX UI URL.
- Choose a download location the agent can read. Check the CLI reference for the flags; the article names only `--json` and `--auto-extract`.
- Example, listing downloaded log files that contain `ERROR`:

```bash
rwx logs <taskId> --auto-extract --json | jq -r '.outputFiles[]' | xargs grep -l "ERROR"
```

- Don't paste whole logs into the prompt. Thousands of lines bloat context, so grep or filter the files instead.
- The MCP server's failed-task output tells agents how to download logs via the CLI. Treat the CLI as a complement to MCP, not a replacement.

## Building container images

RWX builds OCI images natively (`docker build` also works on RWX). Full YAML lives in the `rwx-cloud/rwx-image-example` repo; this is the shape.

- An `image` task configures the image by writing to `$RWX_IMAGE/`: `command`, `user`, and so on.
  ```bash
  echo "$PWD/script.sh" | tee $RWX_IMAGE/command
  ```
- Push with `rwx image push <task-id> --to <remote-tag>`, where the task ID is the `image` task's. Other commands: `rwx image build` (build and pull locally), `rwx image pull`.
- Node.js example: a base like `node:24.11.0-trixie-slim` with `config: none`, then tasks `system` (apt packages, including `curl` and `jq` for `git/clone`), `code` (`git/clone` at the commit SHA), `npm-install` (`npm ci --omit=dev`), and `image`.
  - No `COPY` step. Start with all files and filter per command: `npm-install` filters on `package.json` and `package-lock.json`, so it stays cached until they change.
  - In `image`, set `$RWX_IMAGE/user` to `node` (don't run as root), `$RWX_IMAGE/command` to `node server.js`, and `NODE_ENV=production`.
- Keep build, push and test as separate embedded runs under one orchestrating run. The push run (base `rwx/base`, with `aws/install-cli`, `rwx/install-cli`, `aws/assume-role`) takes the image task ID from `tasks.build-image.tasks.image.id` and the commit SHA as the tag. This keeps push tooling and credentials out of the image. The test run pulls the image, then runs it with `docker: true`, a health check and `rwx-docker-ready-check` before the test command.
- Locked vaults: tasks don't receive the token that started the run. To push such an image, create a service account with `image:access` and `vault:unlock` for each vault used, attach it to a vault the push task can access, and set `RWX_ACCESS_TOKEN` in the push task's env.
- Account IDs, role ARN, region and registry host in the example are placeholders. Replace them.
- The guide's prose and snippet disagree on the Docker preserve option (`preserve-true` vs `preserve-data`). Check the Docker docs before using it.
- Dockerfile syntax is covered in RWX's "Migrating from Dockerfile" docs.

## Running Claude Code on RWX to open a PR

`rwx-cloud/calculator-demo` has `.rwx/claude.yml`, a run that executes Claude Code headlessly and opens a PR from the result. Shape:

- `code`: `git/clone` with `preserve-git-dir: true` so the agent can use git.
- `node`: install via `nodejs/install`, with the version from `rwx/tool-versions` reading `.tool-versions`. `node-modules`: `npm ci`, filtered on `package.json` and `package-lock.json`.
- `claude-code`: `npm install -g @anthropic-ai/claude-code`, then write `~/.claude/settings.json` (`permissions.defaultMode: bypassPermissions`) and `~/.claude.json` (`bypassPermissionsModeAccepted`, `hasCompletedOnboarding`), and set config with `claude config set -g` (autoUpdates off, notifications off, verbose).
- `claude`: `cache: false`, `timeout: 30m`. It runs `claude --dangerously-skip-permissions --append-system-prompt "Provide final result output as a pull request description." -p "$prompt"`, then `claude --continue -p` to generate a PR title. Outputs go to `$RWX_VALUES/` (`claude-result`, `pr-title`, `pr-description`), and the description includes `$RWX_RUN_URL` and the prompt. Env: `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: 1`, `CLAUDE_CODE_OAUTH_TOKEN` from a vault secret, `PROMPT_FILE: ${{ run.dir }}/prompt.md`.
- `create-pull-request`: `github/create-pull-request` with a GitHub app token, `branch-prefix: claude/${{ run.id }}`, and title and body from `tasks.claude.values`.

Bypassing permissions is only reasonable because RWX tasks are sandboxed. Keep the OAuth token in a vault, never in the repo. Pin package versions as the demo does (versions above are the demo's; check for newer).

Full file:

```yaml
base:
  os: ubuntu 24.04
  tag: 1.2

tasks:
  - key: code
    call: git/clone 1.9.5
    with:
      repository: https://github.com/rwx-cloud/calculator-demo.git
      ref: main
      preserve-git-dir: true

  - key: tool-versions
    use: code
    call: rwx/tool-versions 1.0.6
    filter: [.tool-versions]

  - key: node
    call: nodejs/install 1.1.11
    with:
      node-version: ${{ tasks.tool-versions.values.nodejs }}

  - key: node-modules
    use: [node, code]
    run: npm ci
    filter:
      - package.json
      - package-lock.json

  - key: claude-code
    use: node
    run: |
      npm install -g @anthropic-ai/claude-code

      mkdir -p ~/.claude
      cat <<'EOF' > ~/.claude/settings.json
      {
        "permissions": {
          "defaultMode": "bypassPermissions"
        }
      }
      EOF

      cat <<'EOF' > ~/.claude.json
      {
        "bypassPermissionsModeAccepted": true,
        "hasCompletedOnboarding": true
      }
      EOF

      claude config set -g autoUpdates false
      claude config set -g preferredNotifChannel notifications_disabled
      claude config set -g theme dark
      claude config set -g verbose true

  - key: gh
    call: github/install-cli 1.0.8

  - key: claude
    use: [gh, claude-code, code]
    cache: false
    timeout: 30m
    run: |
      echo "Running Claude Code..."

      prompt=$(cat $PROMPT_FILE)
      echo "$prompt"

      echo "Executing prompt..."
      claude --dangerously-skip-permissions \
        --append-system-prompt "Provide final result output as a pull request description." \
        -p "$prompt" | tee "$RWX_VALUES/claude-result"

      echo "Generating title..."
      claude --continue --dangerously-skip-permissions \
        -p "Generate a single line summary of the changes that you just made suitable for a pull request title" | tee "$RWX_VALUES/pr-title"

      echo -e "## Run\n" | tee -a "$RWX_VALUES/pr-description"
      echo -e "$RWX_RUN_URL\n\n" | tee -a "$RWX_VALUES/pr-description"

      echo -e "## Prompt\n" | tee -a "$RWX_VALUES/pr-description"
      echo "$prompt" | tee -a "$RWX_VALUES/pr-description"

      echo -e "\n## Result\n" | tee -a "$RWX_VALUES/pr-description"
      cat "$RWX_VALUES/claude-result" | tee -a "$RWX_VALUES/pr-description"
    env:
      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC: 1
      CLAUDE_CODE_OAUTH_TOKEN: ${{ vaults.doug_test.secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      PROMPT_FILE: ${{ run.dir }}/prompt.md

  - key: create-pull-request
    call: github/create-pull-request 1.0.3
    use: claude
    with:
      github-token: ${{ github-apps.rwx-cloud-bot.token }}
      branch-prefix: claude/${{ run.id }}
      pull-request-title: ${{ tasks.claude.values.pr-title }}
      pull-request-body: ${{ tasks.claude.values.pr-description }}
```

## Why this works

- DAG-based execution and content-based caching keep reruns fast.
- CI runs without a git push/pull and without building container images, so changes validate immediately.
- Tasks are sandboxed with explicit dependencies, so an agent running locally or in the cloud needs no secrets and no up-to-date local dev environment.

The article gives no config snippets. For `.rwx/` run definitions use `rwx docs pull` (above), and confirm flags with `rwx --help` and `rwx run --help`.

## Tool caches

Docs: `rwx docs pull /tool-caches`. A top-level `tool-cache: {vault: <repo>-main}` plus `tool-cache: <file>-<task>` on a task restores the previous run's filesystem on a content-cache miss (uv/npm/go caches, trunk, bazel). Names are unique per vault. Use a **locked** vault permitted only for `main` so PR runs read but never write. Caches expire after 48h; evict with `rwx vaults tool-caches evict`. Vault audit (2026-12): in use in gtm-sdk, cmu-database-group-lectures, reflex-ag-grid, xy, zotero, tui, and here (`oss-hq-main`: test-prompts, dispatch-issues). Locked vaults not yet used for caches: buridan-ui(-trunk), sdk-python-attio(-trunk), sdk-python-linear(-trunk), hermes-main, native. tui-goldens uses unlocked `default`; move it to a locked vault.

## Failed-cron Slack notification

`.rwx/check-closed-issues.yml` runs on a cron; failures are surfaced through an RWX **Run result** notification, not by polling.

- Configure in the RWX UI: Organization settings → Notifications. Requires the RWX Slack app installed.
- Settings: event **Run failed**, definition path `.rwx/check-closed-issues.yml`, trigger **Cron** only, destination a Slack channel (human step; cannot be done from the CLI).
- Verify: with a watched issue closed, `rwx run .rwx/check-closed-issues.yml --wait` should fail and post to the channel.

To track an upstream issue, add it to `watched-issues.json` (see [Tracking upstream issues](../../AGENTS.md#tracking-upstream-issues)); don't open a tracking issue in this repo.
