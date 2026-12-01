# Migration prompt: add an RWX notification dispatch definition to a repo

> Paste everything below the line into an agent working in the target repo, or link it:
> https://github.com/elviskahoro/oss-hq/blob/main/prompts/rwx-notification-dispatch.md
> It is repo-agnostic. Do not edit it per repo.

---

## Goal

RWX notifications (for example `run_completed`) can only start a run through a **notification dispatch definition**: a `dispatch` trigger with a required `notification` param. This repo has none, so the notification has nothing to attach to in the RWX UI. Add one by copying the oss-hq template, which runs a Dagger pipeline that logs the payload. It uses no secrets and has no side effects.

Template files in `elviskahoro/oss-hq` (read them from `main`, for example with `gh api repos/elviskahoro/oss-hq/contents/<path> -q .content | base64 -d`):

- `.rwx/notification-log.yml`
- `ci/notification_log.py`

## Steps

1. **Read first.** Read this repo's `AGENTS.md` / `CLAUDE.md`; repo instructions override this prompt. Check `rwx whoami`; on 403, export the `RWX_ACCESS_TOKEN_<OWNER>` that matches the repo owner as `RWX_ACCESS_TOKEN` (never print it).
2. **Check for existing work.** If `.rwx/` already has a `dispatch` trigger with a `notification` param, stop and report. If `ci/` already holds Dagger programs, match their layout.
3. **Copy both files** into the same paths. Keep `ci/notification_log.py` executable (`chmod +x`).
4. **Adapt `.rwx/notification-log.yml`:**
   - Set the `code` task's `repository` to this repo's clone URL.
   - Public repo: drop the `github-token` line. Private repo: keep it, using `${{ github['<OWNER>'].token }}` for this repo's owner.
   - Match this repo's existing `git/clone` and `rwx/base` versions if they differ; do not write RWX YAML from memory (`rwx docs pull /migrating/rwx-reference`).
   - Keep the pinned `uv` and `dagger` installers with their sha256 checks. Bump a pin only deliberately, and update its checksum with it.
5. **Validate.** `rwx lint .rwx/notification-log.yml`.
6. **Run it.** `rwx run .rwx/notification-log.yml --wait --fail-fast --init notification='{"eventName":"run_completed","runId":"x"}'`. Run it on RWX, since Dagger needs Docker and cannot run in a Conductor sandbox. The task must succeed and log the payload and summary fields.
7. **Document it** in the repo's agent instructions: one short section saying the file is the notification dispatch definition and how it is attached (below).
8. **Open a PR** by the repo's PR workflow. Say in the PR that it must be attached in the RWX UI after merge.

## After merge (a human step)

In the RWX UI, open the notification, choose Delivery methods > Dispatch run, and select `notification-log`. Agents cannot do this step; list it in the PR as a follow-up.

## Done when

- `rwx lint` is clean and the test run succeeded.
- Both files are in the PR, with the clone URL set to this repo.
- The follow-up UI step is stated in the PR body.
