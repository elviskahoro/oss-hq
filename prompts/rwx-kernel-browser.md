# Adoption prompt: run browser tests on RWX against a Kernel cloud browser

> Paste everything below the line into an agent working in the target repo, or link it:
> https://github.com/elviskahoro/oss-hq/blob/main/prompts/rwx-kernel-browser.md
> It is repo-agnostic. Do not edit it per repo.

---

## Goal

This repo's Playwright/Puppeteer/CDP browser tests should run on RWX against a [Kernel](https://www.kernel.sh/browsers) cloud Chromium session instead of a locally downloaded browser: no `playwright install` browser download in CI, no Chromium layer to cache, session ready in well under a second. Use the private org package **`elviskahoro/kernel-browser`** (published 1.0.1, source in oss-hq `rwx-packages/kernel-browser/`). The package creates the session, runs your test command with `KERNEL_CDP_WS_URL` in the environment, and always deletes the session afterwards.

The package is private to the `elviskahoro` RWX org: this only works for repos whose RWX runs are in that org. For a repo in another org, stop and report — it needs its own published copy of the package (see the package README, "Publishing a new version").

## Steps

1. **Read first.** Read this repo's `AGENTS.md` / `CLAUDE.md`; repo instructions override this prompt. Read the package README (oss-hq `rwx-packages/kernel-browser/README.md`, from `main`) — it is the contract. Check `rwx whoami`; on 403, export the `RWX_ACCESS_TOKEN_<OWNER>` that matches the repo owner as `RWX_ACCESS_TOKEN` (never print it).
2. **Check for existing work.** If `.rwx/` already has browser tasks installing Chromium (`playwright install`, `apt-get install chromium`, puppeteer downloads), those are what this replaces. Note which task installs the app's dependencies (npm ci / uv sync) — that task becomes the package call's `use:` anchor, because the package call must be last and runs in the accumulated filesystem of its `use:` chain.
3. **Grant this repo access to the vault.** The shared vault `kernel-browser` exists (unlocked) holding `KERNEL_API_KEY`. Allow this repo's runs to read it:

   ```bash
   rwx vaults access allow --vault kernel-browser \
     --repository-slug <owner>/<repo> --repository-branch-pattern '**'
   ```

   Narrow the branch pattern only if the pipeline's refs are narrower. If this repo must not share the vault, create its own (`rwx vaults create --name <repo>-kernel-browser --unlocked --repository-permission '<owner>/<repo>:**'`) and set `KERNEL_API_KEY` in it; substitute its name below. If the vault has no `KERNEL_API_KEY` yet, stop and ask the user for a Kernel key (dashboard.onkernel.com) — runs fail closed with "secret KERNEL_API_KEY was not found".
4. **Point the tests at CDP.** The tests must connect to the already-running Kernel browser instead of launching one, reusing its default context (so profile cookies/storage apply):
   - Python: `playwright.chromium.connect_over_cdp(os.environ["KERNEL_CDP_WS_URL"])` (pytest-playwright: override the `browser` fixture; do not call `launch()`).
   - Node: `chromium.connectOverCDP(process.env.KERNEL_CDP_WS_URL)`; remove `playwright install`/Puppeteer browser downloads from CI tasks.
   Helpers are provided at `$KERNEL_BROWSER_LIB` (`connect.py`, `connect.mjs`) — see the package README. Gate the CDP path on `KERNEL_CDP_WS_URL` being set so local runs keep launching a local browser.
5. **Copy the wrapper shape.** Start from oss-hq's `.rwx/kernel-browser.yml` (read it from `main`, e.g. `gh api repos/elviskahoro/oss-hq/contents/.rwx/kernel-browser.yml -q .content | base64 -d`). In your repo: keep your clone + dependency-install tasks, then end with:

   ```yaml
   - key: e2e
     use: <last install task>
     call: elviskahoro/kernel-browser 1.0.1
     with:
       kernel-api-key: ${{ vaults['kernel-browser'].secrets.KERNEL_API_KEY }}
       command: <your test command>
   ```

   Keep the trigger of the pipeline you are converting (PR/push/dispatch). Screenshots/video/traces should write under `$KERNEL_ARTIFACT_DIR` so RWX keeps them as artifacts.
6. **Validate.** `rwx lint .rwx/<file>.yml`. Do not write RWX YAML from memory (`rwx docs pull /migrating/rwx-reference`).
7. **Run it.** `rwx run .rwx/<file>.yml --wait`. Success means green, and the `kernel-browser` task log shows `kernel session … ready in <N>ms` plus a clean delete. The task's `create-ms` value (`tasks.<key>.values.create-ms`) is the session-create time.
8. **Document it** in the repo's agent instructions: one short section naming the wrapper file, the package/version, the vault, and the test command from step 7.
9. **Open a PR** by the repo's PR workflow.

## Gotchas (learned live, do not rediscover)

- **A package cannot read vaults itself.** The Kernel API key is passed as a parameter from the calling run's vault — always wire it in the wrapper, never hardcode values. A missing secret fails the run before any Kernel call (`secret "KERNEL_API_KEY" was not found`).
- **Reuse the existing context.** Kernel's SDK guidance: connect over CDP and use `browser.contexts()[0]` (create a page only if none exists). A fresh incognito context does not share the session profile's cookies/storage.
- **`timeout-seconds` is inactivity, not total time.** CDP activity resets it (default 1800s). Raise it only when tests pause longer than that between browser actions.
- **Base image needs python3** (package helper is stdlib-only Python; the package apt-installs it on debian/ubuntu when missing and apt is available). `rwx/base` tasks are not root, so apt can fail there — but rwx/base ships python3, so the fallback never fires on it. For the same non-root reason the helpers live under `<workspace>/.kernel-browser/lib/` (`$KERNEL_BROWSER_LIB`), never `/usr/local/lib`.
- **Infisical keys may hide in subfolders.** Fetching with `infisical secrets get` needs `--recursive` (or the right `--path`); without it the get returns empty and you will copy an empty secret into the vault (Kernel then 401s with "Authentication token required" on an empty bearer token).
- **Never log `KERNEL_CDP_WS_URL` or the live-view URL.** The package logs only the session id and timings; keep it that way (values are still written for downstream tasks: `session-id`, `live-view-url`, `create-ms`).
- **Bumping the package:** wrappers pin `elviskahoro/kernel-browser <version>`; bump deliberately and re-run step 7.

## Done when

- `rwx lint` is clean and the converted pipeline's run is green on RWX, with a `ready in <N>ms` line and no leaked session (dashboard shows no lingering session for the run).
- No CI task downloads a browser anymore (`playwright install` with browsers, Chromium apt installs, Puppeteer downloads removed from the RWX path; local dev may keep them).
- The wrapper and the agent-instructions note are in the PR.
