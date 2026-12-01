# Adopt prompt: roborev + pullfrog review pipeline (Vercel AI Gateway, model fallback)

> Paste everything below the line into an agent working in the target repo.
> It is repo-agnostic. Do not edit it per repo; the agent discovers the repo.
> For repos still on the old `roborev` / `pullfrog` (Kilo) vaults, use
> `roborev-pullfrog-code-review-vault-migration.md` instead.

---

## Goal

Give this repo the same code-review CI/CD pipeline as `elviskahoro/oss-hq`:

- `.rwx/roborev.yml`: dispatch-only review of local work against the base
  branch (`rwx run .rwx/roborev.yml --wait`), the only pre-push gate.
- `.rwx/pullfrog.yml`: PR review gate, status check `RWX: pullfrog-approval`.
- Both call the private RWX packages `elviskahoro/roborev` and
  `elviskahoro/pullfrog`, which run the pi agent through the **Vercel AI
  Gateway** and try an ordered model list (`GATEWAY_MODELS`: free models
  first, paid `deepseek/deepseek-v4.1-flash-1017` last). A model that fails
  preflight, errors, or returns no verdict falls through to the next one.
- Secrets and the model list come from the `code-review` RWX vault. Never
  inline a key or model list in the repo.

Source of truth: oss-hq `main`: `.rwx/roborev.yml`, `.rwx/pullfrog.yml`,
`.roborev.toml`, `skills/roborev-rwx/SKILL.md`, `rwx-packages/`. Read them
first and copy their shape.

## Steps

1. **Auth.** `rwx whoami`. Tokens are org-scoped: export the
   `RWX_ACCESS_TOKEN_<OWNER>` matching the repo owner as `RWX_ACCESS_TOKEN`
   (list names only: `env | grep -E '^RW[XC]_ACCESS_TOKEN_.' | cut -d= -f1`).
   Never print a token or secret value.
2. **Preflight.** The packages and the `code-review` vault live in the
   `elviskahoro` RWX org. If the repo owner is another RWX org, stop and
   report: that org must publish its own copies (`rwx package build --publish`
   from oss-hq `rwx-packages/<name>`) and create its own vault. Also stop if
   `.rwx/roborev.yml` or `.rwx/pullfrog.yml` already exist; use the vault
   migration prompt instead.
3. **Fetch the sources.**
   ```sh
   for f in .rwx/roborev.yml .rwx/pullfrog.yml .roborev.toml skills/roborev-rwx/SKILL.md; do
     gh api repos/elviskahoro/oss-hq/contents/$f -H 'Accept: application/vnd.github.raw'
   done
   ```
   Use the package versions currently in oss-hq's `call:` lines.
4. **Write the wrappers.** Copy both files and change only:
   - the clone `repository:` URL and the `repository:` param (`<owner>/<repo>`);
   - concurrency pool ids: global to the RWX org, so prefix with the repo
     (`<owner>/<repo>:roborev:${{ init.branch }}`, `<repo>/pullfrog-pr-...`);
   - pullfrog's `head.repo.full_name` check, and `base.ref` if the default
     branch is not `main`;
   - the `github-token` source for roborev's clone if the owner differs
     (`${{ github['<owner>'].token }}`).

   Keep these params exactly (vault references, not values):
   ```yaml
   gateway-models: ${{ vaults['code-review'].vars.GATEWAY_MODELS }}
   gateway-api-key: ${{ vaults['code-review'].secrets.AI_GATEWAY_API_KEY }}
   ```
   Pullfrog's `github-token` is
   `${{ vaults['code-review'].github-apps.rwx-automation-elviskahoro.token }}`;
   its pool conditions use `vaults['code-review'].vars.PULLFROG_POOL_CAPACITY`.
5. **`.roborev.toml`.** Commit one with `agent = "pi"` and
   `model = "vercel/<first model in the waterfall>"` plus a comment that the
   pipeline overrides the model per attempt from `GATEWAY_MODELS`. The
   `vercel/` prefix is required for pi.
6. **Vault access (human step).** The repo needs access to the `code-review`
   vault (secret `AI_GATEWAY_API_KEY`, var `GATEWAY_MODELS`, optional var
   `PULLFROG_POOL_CAPACITY`, GitHub app `rwx-automation-elviskahoro`); public
   repos also need "allow public repositories". You cannot grant this
   yourself. If the first run fails on a missing vault or secret, report it as
   a blocker; do not work around it. `GATEWAY_MODELS` is one
   `id|context|max-output|timeout-seconds` per line; copy the context,
   max-output and timeout values from the oss-hq var for these, in order:
   1. `nvidia/nemotron-3.5-lightning-free` (free, about 50s)
   2. `reflection/beam-free` (free, about 3.5 min)
   3. `deepseek/deepseek-v4.1-flash-1017` (paid fallback)
7. **Docs.** Add a short section to the repo's `AGENTS.md` (or `CLAUDE.md`):
   roborev runs only via `rwx run .rwx/roborev.yml --wait` and is the only
   pre-push gate; the model list is the `GATEWAY_MODELS` waterfall (reorder by
   editing the vault var); pullfrog posts nothing on the PR, its findings are
   at the end of the run log.
8. **Optional gate.** Ask before adding a GitHub ruleset that requires the
   status check `RWX: pullfrog-approval` on the default branch.
9. **Verify.**
   - `rwx lint .rwx/roborev.yml .rwx/pullfrog.yml`
   - `rwx run .rwx/roborev.yml --wait`; the log should show the waterfall
     attempts and end with `roborev: Review Passed`. On failure read
     `rwx logs <task-id>`, fix, re-run. A fall-through to the paid model is
     expected only when earlier models fail; report which model answered.
10. **Commit** with Conventional Commits and no AI attribution lines. Do not
    push or open a PR unless asked. If the repo uses a PR issue-link check,
    follow it.

## Report

State: files added, package versions used, the model that produced the
verdict, the `rwx run` URL, and any blockers (vault access, org mismatch,
ruleset not added).
