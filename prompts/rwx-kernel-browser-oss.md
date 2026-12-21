# Adoption prompt: run browser tests on RWX with Kernel's open-source browser image

> Paste everything below the line into an agent working in the target repo, or link it:
> https://github.com/elviskahoro/oss-hq/blob/main/prompts/rwx-kernel-browser-oss.md
> It is repo-agnostic. Do not edit it per repo.

---

## Goal

This repo's Playwright/Puppeteer/CDP browser tests should run on RWX against the open-source browser from [kernel/kernel-images](https://github.com/kernel/kernel-images) — the Chrome-for-Testing build its Dockerfiles pin, published as the public `onkernel/chromium-headless` Docker Hub image — **without** Kernel's hosted API: no API key, no vault, no per-session cost, no session quota. Use the private org package **`elviskahoro/kernel-browser-oss`** (published 1.0.2, source in oss-hq `rwx-packages/kernel-browser-oss/`). It is the self-hosted variant of `elviskahoro/kernel-browser`; the env contract (`KERNEL_CDP_WS_URL`, `KERNEL_BROWSER_LIB` helpers, `KERNEL_ARTIFACT_DIR`) is identical, so this is a base-image + call-site change, not a test-code change.

The package is private to the `elviskahoro` RWX org: this only works for repos whose RWX runs are in that org. For a repo in another org, stop and report — it needs its own published copy (see the package README, "Publishing a new version").

Choose the hosted variant instead if the tests need stealth proxies, managed auth, persistent profiles, or live view. This OSS variant is headless CDP only.

## Steps

1. **Read first.** Read this repo's `AGENTS.md` / `CLAUDE.md`; repo instructions override this prompt. Read the package README (oss-hq `rwx-packages/kernel-browser-oss/README.md`, from `main`) — it is the contract. Check `rwx whoami`; on 403, export the `RWX_ACCESS_TOKEN_<OWNER>` matching the repo owner as `RWX_ACCESS_TOKEN` (never print it).
2. **Check for existing work.** If `.rwx/` already calls `elviskahoro/kernel-browser` (hosted), this is a variant swap: same tests, same helpers, different base + call. Note which task installs dependencies (`npm ci` / uv sync) — that task becomes the package call's `use:` anchor, because the package call must be last.
3. **Pick the source.**
   - `source: image` (default, recommended): the run's `base.image` becomes `onkernel/chromium-headless@sha256:<digest>` with `config: none`. Pin by digest (Docker Hub tags are short SHAs of kernel-images `main`; pick deliberately, never `latest`). Your clone/install tasks then run inside the kernel image (Ubuntu 22.04 + Node 22, root) — check nothing needs a different base OS/runtime version.
   - `source: download`: keep your base; the package fetches the pinned Chrome-for-Testing zip. The base must already have Chrome's system libraries (the deb-deps list in kernel-images' Dockerfile). Prefer `image` unless the base cannot change.
4. **Point the tests at CDP.** Same as the hosted variant: connect to the running browser instead of launching one, reusing its default context. Python: `playwright.chromium.connect_over_cdp(os.environ["KERNEL_CDP_WS_URL"])` (omit `launch()`, skip browser downloads). Node: `chromium.connectOverCDP(process.env.KERNEL_CDP_WS_URL)`. Helpers at `$KERNEL_BROWSER_LIB` (`connect.py`, `connect.mjs`). Gate on `KERNEL_CDP_WS_URL` so local runs keep launching locally. Note the kernel image already ships global `playwright-core`/`@playwright/test` (bare, no browser) — a caller may not even need to install Playwright's driver separately, but version pinning stays the caller's choice.
5. **Copy the wrapper shape.** Start from oss-hq's `.rwx/kernel-browser-oss.yml` (read it from `main`, e.g. `gh api repos/elviskahoro/oss-hq/contents/.rwx/kernel-browser-oss.yml -q .content | base64 -d`). In your repo: base = kernel image pinned by digest + `config: none`; an apt `system` task (`curl git jq python3 ca-certificates libatomic1`) ahead of `git/clone`; your install tasks; then:

   ```yaml
   - key: e2e
     use: <last install task>
     call: elviskahoro/kernel-browser-oss 1.0.2
     with:
       command: <your test command>
   ```

   Keep the trigger of the pipeline you are converting.
6. **Validate.** `rwx lint .rwx/<file>.yml`. Do not write RWX YAML from memory (`rwx docs pull /migrating/rwx-reference`).
7. **Run it.** `rwx run .rwx/<file>.yml --wait`. Success means green, the log shows `oss chromium (Google Chrome for Testing …) ready in <N>ms`, and Chromium is stopped afterwards (profile dir removed). Screenshots/video/traces under `$KERNEL_ARTIFACT_DIR` come back as artifacts.
8. **Document it** in the repo's agent instructions: one short section naming the wrapper file, the package/version, the pinned image digest, and the test command from step 7.
9. **Open a PR** by the repo's PR workflow.

## Gotchas (learned live, do not rediscover)

- **No vault, no key — by design.** Nothing to grant. The image is public on Docker Hub; RWX caches the base pull like any other.
- **Playwright's driver needs `libatomic1`** in the kernel image (`node: error while loading shared libraries: libatomic.so.1`) — the wrapper's apt line includes it; keep it for Python Playwright.
- **`rwx/base` and `/usr/local/lib` are non-root/no-go.** Helpers live in `<workspace>/.kernel-browser/lib/`; a `config: none` kernel-image base is root, so apt works there.
- **Download mode + Python `zipfile` drops exec bits**, and Chromium then dies at `chrome_crashpad_handler: Permission denied` before CDP opens. The package preserves zip modes; if you fork the download logic, keep that step.
- **Download mode needs Chrome's deb deps present** (libnspr4/libnss3/…). Tooling fails listing the missing libraries; the kernel image base already has them.
- **CDP port is 9223, not 9222.** 9222 is kernel-images' ncat proxy for their hosted/unikernel runtime; in-task we connect to Chromium directly. The package fetches `/json/version` itself — tests only consume `KERNEL_CDP_WS_URL`.
- **Headful is not supported**: `onkernel/chromium-headful` needs its X/WM/neko stack. Headless CDP only.
- **Bumping the browser** = new digest in `base.image` (or new `chrome-version` in download mode), deliberately, with a re-run of step 7. Wrappers pin the package version the same way.

## Done when

- `rwx lint` is clean and the converted pipeline's run is green on RWX, with a `ready in <N>ms` line and no Chromium left running.
- No CI task downloads a browser anymore, and local runs still work (CDP path gated on `KERNEL_CDP_WS_URL`).
- The wrapper (with pinned digest) and the agent-instructions note are in the PR.
