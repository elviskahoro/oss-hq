# AGENTS.md

Sandbox for provisioning Conductor cloud workspaces and the agent tooling around them (roborev, trunk, RWX, Flox). See [README.md](README.md) for the overview and the skill index; each task has a skill under [`skills/`](skills/). `CLAUDE.md` is a symlink to this file.

## Commits

After a change is verified (tests, `rwx run` for CI or lint config, render checks), commit it without waiting to be asked.

- Use Conventional Commits and end the message with the attribution line the session supplies (a system-reminder from the harness); if none is given, omit it.
- Do not push, merge, or open a PR unless asked.
- Never commit build output, caches, or secrets.
- This replaces the default "commit or push only when the user asks" for commits only; pushing still needs a request.

## Environment preflight

Cloud workspaces often install CLIs under `~/.local/bin` while a new agent shell starts with a narrower `PATH`. Before saying `rwx`, roborev, or another required CLI is missing or unavailable — or asking to skip the roborev pre-push gate — run session preflight once and keep the probe output in the transcript. Full protocol: [`skills/environment-preflight/SKILL.md`](skills/environment-preflight/SKILL.md).

- Probe with `command -v` on the current `PATH`, then `~/.local/bin`, `/usr/local/bin`, and other known install dirs; read `~/.conductor-setup.log` when present.
- Export discovered bin dirs into `PATH` for the session. Durable PATH fixes belong in the Conductor setup wrapper (here: `.conductor/settings.toml`), not advice to edit `~/.bashrc` in an ephemeral sandbox.
- Say **not found at** probed locations with evidence attached; do not claim **not installed** without setup-log or provisioning proof.
- An explicit user order to skip roborev still requires post-push recovery: run `rwx run .rwx/roborev.yml --wait` on the pushed HEAD and report the verdict.

## RWX

Agents run CI on [RWX](https://www.rwx.com) before opening a PR. Full detail: [`skills/rwx/SKILL.md`](skills/rwx/SKILL.md).

### Use the sandbox whenever possible

**Default to the RWX sandbox for running anything:** tests, scripts, builds, linters, one-off checks, and trying uncommitted changes. Run `rwx sandbox exec -- <cmd>` (config: [`.rwx/sandbox.yml`](.rwx/sandbox.yml)) instead of running locally or writing a throwaway `rwx run` definition.

- Use `rwx run .rwx/<file>.yml` for full CI pipelines and roborev.
- Run locally only what the sandbox cannot do, such as work that needs local credentials or host state.
- `exec` runs a program, not a shell line: wrap pipelines in `bash -c '...'`.
- Local edits sync to the sandbox, and sandbox changes sync back. Check `git status` afterwards.
- Stop only your own sandbox, by ID: `rwx sandbox stop --id <id>`. A bare `stop` can stop another session's sandbox.

### Authentication

- Check first: `rwx whoami`. The CLI reads `--access-token`, then `$RWX_ACCESS_TOKEN`, then `~/.config/rwx/accesstoken`. The cloud startup script validates `RWX_ACCESS_TOKEN` and writes that file ([`conductor-startup-script`](skills/conductor-startup-script/SKILL.md)).
- Tokens are scoped to one RWX organization. Injected vars are named `RWX_ACCESS_TOKEN_<OWNER>` / `RWC_ACCESS_TOKEN_<OWNER>`; list names only with `env | grep -E '^RW[XC]_ACCESS_TOKEN_.' | cut -d= -f1`. Before the first `rwx` command in a session, export the one matching the repo owner as `RWX_ACCESS_TOKEN` (snippet in the skill). A 403 or unauthorized means the token is unset or for the wrong org: re-export the right one and retry. IDs only resolve in the owning org, so switch tokens on not-found/unauthorized.
- Never print, log, or commit a token.

### What you can do

- Tests run on RWX, not locally: pytest isn't installed in Conductor sandboxes, so don't install it or skip tests. Export the owner's `RWX_ACCESS_TOKEN_<OWNER>` as `RWX_ACCESS_TOKEN`, then `rwx run .rwx/<file>.yml --wait --fail-fast` (e.g. `.rwx/test-prompts.yml` runs the pytest suite and the prompts-drift check); `rwx logs <task-id>` for failures. These are not a pre-push gate: the only pipeline required before a push is roborev; tests, trunk-check and integration run on the PR and are watched after the push (`gh pr checks <n> --watch --fail-fast`; see `prompts/conductor/create-pr.md` Step 13).
- `rwx run .rwx/<file>.yml --wait --fail-fast`: run CI on the working tree, uncommitted changes included, with no commit or push. `--target <task>` runs one task.
- `rwx results` / `rwx runs list` / `rwx logs`: see what failed and pull the logs. Fix and re-run until green, then open the PR.
- `rwx lint .rwx/<file>.yml`: validate after every edit to `.rwx/*.yml`.
- `rwx sandbox exec -- <cmd>`: persistent cloud sandbox for the inner loop.
- `rwx artifacts download`: fetch outputs, e.g. Dagger results (Dagger can't run in Conductor sandboxes; run it in an RWX task).
- `rwx image build|push`: build container images natively.
- `rwx docs search "<q>"` / `rwx docs pull <path>`: current docs. Use Bash, not WebFetch. Don't write `.rwx` YAML from memory; `rwx docs pull /migrating/rwx-reference` first.
- Migrating GitHub Actions: [`migrate-from-gha`](skills/migrate-from-gha/SKILL.md), then [`review-gha-migration`](skills/review-gha-migration/SKILL.md).

### Duplicate crons (one per VCS provider)

This repo is registered with RWX through both GitHub and Entire, so each `on.cron` entry exists twice (`rwx crons list` shows two rows per key) and fires two runs per tick. The vault-locked `entire-agent` run only works from the Entire provider; the GitHub one fails with "vault ... is locked" (#292).

- `rwx crons show` doesn't expose the provider and a run doesn't name its cron ID. To find the GitHub cron, pause one of the pair and check at the next tick which run disappeared (`rwx results <run> --format json | grep VcsProvider`). Resume and swap if the wrong one was paused.
- Current state (2026-12-17): paused the GitHub rows, `entire-agent` `e0a434ec-f1f9-41d8-ac64-0452c08be76b` and `weekly-claims-report` `fc0e12d4-aa9c-4874-af4a-4deca30ebd39` (the latter by ID ordering, unverified), and `check-closed-issues` GitHub row `d792b4b1-1ffc-4c1f-bc82-ba8dbbaa57db` (2026-12-21: the 2026-12-18 pause of `779e5f0e-9eb0-4824-8c11-97eb42ba7e15` had paused the Entire row — verified via the Dec 19/20 runs' `VcsProvider: github` — so `779e5f0e` was resumed and the GitHub row paused instead). `scripts/check-closed-issues.py` also skips a Slack post identical to one in the last hour. Fix at the source by removing one provider registration in RWX org settings.

### PRs closed unmerged by the RWX bot

sdk-python-linear#338 (2026-12-10) was closed with no comment by `rwx-elviskahoro-all[bot]` (the RWX GitHub App), not Trunk, Pullfrog or the sweeper; no repo `.rwx/*.yml` closes PRs, so it was an API call with the RWX token. Find the actor with `gh api repos/<owner>/<repo>/issues/<n>/events --jq '.[]|select(.event=="closed")|.actor.login'`; if the head SHA still matches, `gh pr reopen <n>`. Agents must never close PRs; comment instead.

### Vault links

When pointing a person at an RWX vault, give its deep link, built per [`skills/rwx-vault-link`](skills/rwx-vault-link/SKILL.md).

### Roborev pipeline

[`.rwx/roborev.yml`](.rwx/roborev.yml) is dispatch-only (`on: cli`; no PR check, comment or status) and reads secret `AI_GATEWAY_API_KEY` and var `GATEWAY_MODELS` from the `code-review` RWX vault (Vercel AI Gateway; `GATEWAY_MODELS` is an ordered waterfall, one `id|context|max-output|timeout-seconds` per line, free models first and paid `deepseek/deepseek-v4.1-flash-1017` last; a model that fails preflight or returns no verdict falls through to the next; reorder by editing the var). Pullfrog uses the same vault. The only way to run roborev: `rwx run .rwx/roborev.yml --wait`. The logic lives in the private RWX packages `elviskahoro/roborev` and `elviskahoro/pullfrog` (sources in [`rwx-packages/`](rwx-packages/), published with `rwx package build --publish` from each directory after a version bump); a repo's `.rwx/roborev.yml` and `.rwx/pullfrog.yml` are thin wrappers that pass the repo name and the vault values. Other repos adopt them by copying the two wrappers (packages are org-scoped, so repos outside the elviskahoro RWX org need their own publish). See [`skills/roborev-rwx/SKILL.md`](skills/roborev-rwx/SKILL.md).

### Entire Trail Agents

[`.rwx/entire-agent.yml`](.rwx/entire-agent.yml) runs Entire's self-hosted review agent on cron (every 5 minutes, `serve --once`) with a Claude subscription token. Secrets `ENTIRE_TOKEN` and `CLAUDE_CODE_OAUTH_TOKEN` live in the `entire-agent` RWX vault, which is unlocked on purpose so `rwx run` works; do not re-lock it. Only Entire-native projects (`et/...`) work. See [`skills/entire-agents-rwx/SKILL.md`](skills/entire-agents-rwx/SKILL.md).

### Failing checks and Pullfrog

Always fix every other failing CI/CD check first. Never wait on Pullfrog: its result is reset on every push, so waiting on it is wasted. Fix the other failures, push, and let Pullfrog re-run against the final state.

### No-attribution check

[`.rwx/check-no-attribution.yml`](.rwx/check-no-attribution.yml) runs on PRs (and `rwx run`) and fails if the PR body or any commit has an AI attribution line (`🤖 Generated with Claude Code`, `Co-Authored-By: Claude`). Logic: [`scripts/check-no-attribution.sh`](scripts/check-no-attribution.sh).

### Fan-out across repos

[`scripts/dispatch-rwx-clone-repo.sh`](scripts/dispatch-rwx-clone-repo.sh) finds owner repos whose `.rwx/*.yml` use a task keyed `code` and dispatches one Conductor workspace per repo to rename it to `clone-repo` (PR via `prompts/conductor/create-pr.md`).

- Dry-run by default; `--run` creates workspaces. Pass explicit `repo` (or `repo=branch` for a `code` task only on an unmerged branch) to target one repo, e.g. `--run cmu-database-group-lectures`. Test on one repo before fanning out.
- Workspace names are `<short-repo>-rename_rwx_code_task` (`sdk-python-attio` -> `attio`, `cmu-database-group-lectures` -> `cmu`); add shortenings by the "Short repo label" comment in the script.
- Discovery scans default branches only and the pattern is loose; review matches before `--run`.

### Propagating prompt changes

Repos should hold pointers, not copies: `install-conductor-prompts.py --pointers` writes short stubs into a repo's `.conductor/settings.toml` that fetch `prompts/conductor/*.md` from oss-hq `main`, so a merge here reaches them with no re-install (the agent follows `main` unless a workspace sets `CONDUCTOR_PROMPTS_REF` to a SHA or tag, e.g. in `[environment_variables]`). Repos still holding embedded copies need a one-time migration: [`scripts/dispatch-conductor-prompts.sh`](scripts/dispatch-conductor-prompts.sh) opens one workspace per repo to run `--pointers` and PR it. Dry-run by default; `--run` creates workspaces (the `conductor` CLI is at `/Applications/Conductor.app/Contents/Resources/bin`). Discovery finds only default-branch settings with `create_pr`; pass repos to target some. oss-hq itself keeps embedded copies (self-hosting drift check).

### PR issue-link check

[`.rwx/check-pr-issue-link.yml`](.rwx/check-pr-issue-link.yml) (script [`scripts/check-pr-issue-link.sh`](scripts/check-pr-issue-link.sh)) fails a PR whose body has no `Closes|Fixes|Resolves #N`, `Refs #N` (partial work) or `No issue: <reason>`; bot PRs are skipped. It is what makes the claim release in the create-pr prompt hold. Other repos adopt it by copying the file with their own clone URL.

### Weekly label report

[`.rwx/claims-report.yml`](.rwx/claims-report.yml) (script [`ci/claims_report.py`](ci/claims_report.py), read-only, secret `GITHUB_ISSUES_TOKEN`) runs Mondays 14:00 UTC across our three owners and lists claims with no open PR and open issues with no `type::*` label as Markdown in the task log. It fails the run when anything is listed so the RWX failed-cron notification delivers it. On demand: `rwx run .rwx/claims-report.yml --wait`.

### Issues to workspaces

[`.rwx/dispatch-issues.yml`](.rwx/dispatch-issues.yml) (Dagger; secrets `GITHUB_ISSUES_TOKEN`, `CONDUCTOR_API_KEY`) lists open issues for given repos and opens a workspace per issue with the create-pr prompt via the Conductor API; dry-run unless `run=1`. See [`skills/issue-workspaces/SKILL.md`](skills/issue-workspaces/SKILL.md).

"Dispatch a workspace for every open issue" means the GitHub pipeline above, not the Linear inbox (the Linear MSG team's Triage is emails, not coding tasks). Confirm the repo list first, dry-run, try `limit=1`, then fan out. Skips: `status::*`, `gas-city`, untrusted authors; `needs-human` is dispatched plan-first for this user (see the skill).

### Notification dispatch template

[`.rwx/notification-log.yml`](.rwx/notification-log.yml) (Dagger pipeline [`ci/notification_log.py`](ci/notification_log.py)) is the template for an RWX notification dispatch definition: a `dispatch` trigger with a required `notification` param, which RWX needs before a notification can start a run. It only logs the payload (no secrets, no side effects). Copied from SanhedrinTech/isabel-may#187. Adopt it by pointing an agent at [`prompts/rwx-notification-dispatch.md`](prompts/rwx-notification-dispatch.md) (or copy both files and change the clone URL), then attach it in the RWX UI under Delivery methods > Dispatch run > notification-log. Test: `rwx run .rwx/notification-log.yml --wait --init notification='{"eventName":"run_completed","runId":"x"}'`.

### Cloudflare image template

[`rwx-packages/cloudflare-image/`](rwx-packages/cloudflare-image/) (`elviskahoro/cloudflare-image`, published 1.0.0) builds an OCI image natively on RWX from the caller's tasks and pushes it to `registry.cloudflare.com/<account>/<repo>:<tag>` with short-lived credentials minted via the Cloudflare API. Thin wrapper: [`.rwx/cloudflare-image.yml`](.rwx/cloudflare-image.yml). The shared `cloudflare-image` RWX vault (unlocked) holds `CLOUDFLARE_API_TOKEN`/`CLOUDFLARE_ACCOUNT_ID` (also in Infisical `/cloudflare`); other repos need `rwx vaults access allow` per repo. Adopt it by pointing an agent at [`prompts/rwx-cloudflare-image.md`](prompts/rwx-cloudflare-image.md). Test: `rwx run .rwx/cloudflare-image.yml --wait` (proven live: image listed by `wrangler containers images list`).

### Kernel browser template

[`rwx-packages/kernel-browser/`](rwx-packages/kernel-browser/) (`elviskahoro/kernel-browser`, published 1.0.1) runs a browser-test command on RWX against a Kernel cloud Chromium session instead of a locally downloaded browser: it creates the session (observed 296ms), runs `command` with `KERNEL_CDP_WS_URL`/`KERNEL_SESSION_ID`/`KERNEL_LIVE_VIEW_URL`/`KERNEL_BROWSER_LIB`/`KERNEL_ARTIFACT_DIR` in the env, and always deletes the session. Playwright connects over CDP reusing the session's default context (helpers in `$KERNEL_BROWSER_LIB`: `connect.py`, `connect.mjs`); the caller's own playwright package is required (the package installs none). Call it last, with `use:` on the task that installed the test dependencies. Thin wrapper: [`.rwx/kernel-browser.yml`](.rwx/kernel-browser.yml). The shared `kernel-browser` RWX vault (unlocked) holds `KERNEL_API_KEY` (source of truth: Infisical prod project `7b77cfdf…`, subfolder — fetch with `infisical secrets get KERNEL_API_KEY --env prod --recursive`); other repos need `rwx vaults access allow` per repo. Adopt it by pointing an agent at [`prompts/rwx-kernel-browser.md`](prompts/rwx-kernel-browser.md). Test: `rwx run .rwx/kernel-browser.yml --wait` (proven live: succeeded, screenshot artifact `kernel-browser/smoke.png`, session deleted). Package helper test: `bash rwx-packages/kernel-browser/test-helpers.sh`. Self-hosted variant: [`rwx-packages/kernel-browser-oss/`](rwx-packages/kernel-browser-oss/) (`elviskahoro/kernel-browser-oss`, published 1.0.2) uses Kernel's open-source browser image (`onkernel/chromium-headless` from kernel/kernel-images, digest-pinned as the run base, or a pinned Chrome-for-Testing download) launched in-task — same env contract, no API key/vault. Wrapper: [`.rwx/kernel-browser-oss.yml`](.rwx/kernel-browser-oss.yml); adopt via [`prompts/rwx-kernel-browser-oss.md`](prompts/rwx-kernel-browser-oss.md). Proven live both modes (image: chromium ready in 344ms; download: green after preserving zip exec bits).

### Tach fork submodule

### Linter and fork submodules

Our OSS linter plugins live in-tree as submodules under [`linters/`](linters) (`oss-linter-trunk-config`, `oss-linter-trunk-pyrefly`, `oss-linter-trunk-tach`, `oss-linter-trunk-mojo-check`, `oss-linter-trunk-add-trailing-comma`); clone with `git submodule update --init linters`. Work on a branch inside the relevant submodule, push there, tag/release as needed, then commit the pointer bump here and bump the matching plugin `ref` in [`.trunk/trunk.yaml`](.trunk/trunk.yaml). `linters/**` is excluded from tach, pyrefly and trunk in this repo — each plugin is linted and tested in its own repo.

[`forks/tach/`](forks/tach) is a submodule of our fork `elviskahoro/tach` (`upstream` remote = `gauge-sh/tach`). [`forks/pullfrog/`](forks/pullfrog) (`elviskahoro/pullfrog`, upstream `pullfrog/pullfrog`) and [`forks/roborev/`](forks/roborev) (`elviskahoro/roborev`, upstream `kenn-io/roborev`) are submodules too. Work on a branch inside a submodule, push there, then commit the pointer bump here. [`pyrefly-fork/`](pyrefly-fork) stays a submodule of `elviskahoro/pyrefly` at the repo root (its tree is too large to vendor as a subtree). `forks/**`, `linters/**` and `pyrefly-fork/**` are excluded from tach and trunk.

Forks stay current by rebase, never merge: each fork's `main` is `upstream/main` plus our patches. [`scripts/sync-forks.sh`](scripts/sync-forks.sh) checks ahead/behind, rebases, and force-with-lease pushes after verifying ahead-only; an agent resolves conflicts between script runs. Full flow (including the pullfrog `pullfrog-ref` pin and package publish after a sync): [`skills/fork-sync`](skills/fork-sync/SKILL.md).

### Tracking upstream issues

Two kinds are tracked with no list entry: issues we filed in repos we don't own, and the `Upstream: <url>` line of any open issue of ours labeled `status::blocked-external`. So when one of our issues waits on an upstream one, add that line to its body and add the label (gh-dash then hides it).

Otherwise, "track this issue" (an issue in another repo we're waiting on) means: add it to the watchlist [`watched-issues.json`](watched-issues.json) as `{ "repo", "number", "why" }`. The `check-closed-issues` cron ([`.rwx/check-closed-issues.yml`](.rwx/check-closed-issues.yml)) fails when a watched item closes, and RWX notifies (see [`skills/rwx/SKILL.md`](skills/rwx/SKILL.md)). Do **not** open a tracking issue in this repo or use claim labels for this. Past mistake: an agent opened a redundant tracking issue (#189) because the instructions didn't say this. Filing the upstream issue itself is separate and only on request. Check the script with `python3 scripts/check-closed-issues.py watched-issues.json 2099-01-01T00:00:00Z`.

### Reporting to Linear

Reporting findings to Linear moved to the `ai` repo: `.rwx/report-to-linear.yml` there (`rwx run` it from `SanhedrinTech/ai`, with `--init repo=oss-hq`).

## Working issues and labels

Claim an issue before any work. Labels are a signal, not a lock. Canonical protocol (claim comment format `claim: <id> <branch> <UTC time>`, verify, takeover): [`AGENT-LABELS.md`](AGENT-LABELS.md); short version: [`skills/github-issue-claims`](skills/github-issue-claims/SKILL.md).

**GitHub issues are the tracker, never Linear.** Every coding task and PR — and every follow-up found while doing one — gets a GitHub issue in the owning repo, claimed per the protocol below and closed by the PR's `Closes #N`. Never create a Linear ticket for PR work (agents kept doing this: AI-1150, AI-1151, AI-1152 in Dec 2026, all for PR-bound work). A Linear link handed to you for a code task is context to mirror into a GitHub issue, not a ticket to work from. Linear stays only for what already names it: the `ai` repo's report-to-Linear pipeline, the MSG team's email inbox, and the beads-sync pull pilot ([`skills/beads-sync`](skills/beads-sync/SKILL.md)) — none track PRs. If the work an earlier session filed in Linear reaches you, create the GitHub issue, link the Linear ticket from it as context, and say so in your handoff.

| Label | Meaning |
| --- | --- |
| `status::in_progress` | Claimed and being worked on by an agent. Do not pick up. |
| `status::blocked` | Waiting on another issue in this repo ("blocked by #N"). |
| `status::blocked-external` | Waiting on something outside the repo (another repo, upstream, a vendor). |
| `status::deferred` | Parked on purpose; revisit date is in a comment. |
| `needs-human` | A person must decide. Agents must not pick up. |
| `gas-city` | Routed to Gas City. Conductor dispatch must not pick up. |
| `stale-claim` | Claim has no recent heartbeat; reclaimable. |

### Picking up work

1. Never pick up an issue labeled `needs-human`, `status::in_progress`, `status::blocked`, `status::blocked-external`, `status::deferred`, or `gas-city`.
2. An issue labeled `stale-claim` may be reclaimed. Re-claim it and comment that you took over.

### Claiming (required before any work)

3. Claim first: add `status::in_progress`, assign yourself, and leave a one-line "starting" comment.
4. If `status::in_progress` is already present, stop. Two agents must never work one issue.
5. Re-read the labels right after claiming. If another agent claimed at the same moment, back off.
6. For long-running work, comment periodically so the claim does not become a `stale-claim`.

### Releasing

7. When done, put `Closes #N` in the PR body and remove `status::in_progress` once the PR is open. Merge closes the issue.
8. If you abandon or fail, remove `status::in_progress` and comment what happened and what remains. Never leave a dead claim.
9. If you need a decision you cannot make, remove `status::in_progress`, add `needs-human`, and comment the exact question. Do not guess. Never remove `needs-human` yourself.

### Blocked and deferred

10. Blocked by another issue in this repo: add `status::blocked`, comment "blocked by #N", and release the claim.
11. Blocked by something outside the repo: add `status::blocked-external`, comment what you are waiting on, and release the claim.
12. Never set `status::deferred` yourself. Only a human parks work.

### Visibility

13. gh-dash hides issues labeled `status::*` and `gas-city`, so label hygiene decides what humans see.
