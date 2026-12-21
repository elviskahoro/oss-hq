# elviskahoro/kernel-browser

> Self-hosted alternative: [`elviskahoro/kernel-browser-oss`](../kernel-browser-oss/README.md) runs Kernel's open-source `kernel-images` Chromium in-task — same env contract, no API key, no per-session cost, no stealth/profiles/live-view.

Runs a browser-test command on RWX against a [Kernel](https://www.kernel.sh/browsers) cloud Chromium session instead of a locally installed/downloaded browser: the package creates a session (`POST /browsers`, typically ready in well under a second), runs `command` with the CDP endpoint in the environment, and **always deletes the session afterwards** (pass, fail, or signal). No Chromium download, no `playwright install`, no local browser binary to cache or rot.

The caller's Playwright/Puppeteer connects over CDP and reuses the session's existing default context, so a Kernel profile's cookies/storage are visible:

```python
# python (caller's own playwright package)
import os
from playwright.async_api import async_playwright
browser = await playwright.chromium.connect_over_cdp(os.environ["KERNEL_CDP_WS_URL"])
page = browser.contexts[0].pages[0]
```

```js
// node (caller's own playwright package)
import { chromium } from 'playwright';
const browser = await chromium.connectOverCDP(process.env.KERNEL_CDP_WS_URL);
const page = browser.contexts()[0].pages()[0];
```

Or use the bundled helpers (written to `$KERNEL_BROWSER_LIB` = `<workspace>/.kernel-browser/lib/` in the test task — workspace-relative because `rwx/base` tasks are not root and cannot write to `/usr/local/lib`): `connect.py` (`kernel_page()` / `kernel_browser()` async context managers) and `connect.mjs` (`connectKernel()`). They resolve `playwright` from the caller's environment/cwd, not from the helper directory.

Because a package cannot read vaults itself, the caller passes the Kernel API key as a parameter (from a vault, as roborev/pullfrog do). Lifecycle calls use a stdlib-only Python helper embedded in the package — no Kernel SDK version to pin, no pip install in the test task.

## Caller contract

- Call the package **last**, with `use:` pointing at the task that installed the caller's dependencies (Playwright + test runner). The command runs in that accumulated filesystem.
- `command` is a shell script (multiline OK). Its exit code is the task's exit code. Env provided: `KERNEL_CDP_WS_URL`, `KERNEL_SESSION_ID`, `KERNEL_LIVE_VIEW_URL`, `KERNEL_BROWSER_LIB`, `KERNEL_ARTIFACT_DIR` (`$RWX_ARTIFACTS/kernel-browser` — point Playwright screenshot/video/trace output here so RWX keeps them as artifacts).
- The CDP URL and live-view URL are **never logged**. Outputs (values): `session-id`, `live-view-url`, `create-ms` (session-create wall time, the "fast loading" evidence).
- Base image needs `python3` (the helper is stdlib-only; the package apt-installs it on debian/ubuntu bases when missing). Node-only slim bases already ship python3 in practice; if in doubt use a python or full ubuntu base.
- `timeout-seconds` is Kernel's *inactivity* timeout (CDP/live-view activity resets it; default 1800s, min 10, max 259200). Raise it only if tests pause >30 min between actions. The RWX task timeout is 90m.
- Session cleanup is `trap … EXIT INT TERM` → `DELETE /browsers/{id}`. If the RWX task is hard-killed, the session still idle-expires per `timeout-seconds`.

## Parameters

| Parameter | Required | Notes |
| --- | --- | --- |
| `kernel-api-key` | yes | From a vault. Key from dashboard.onkernel.com |
| `command` | yes | Shell script run with the browser env (see above) |
| `timeout-seconds` | no | Kernel inactivity timeout, default `1800` |
| `stealth` | no | Default `true` (challenge handling + stealth proxy). Note: upstream deprecated for `challenge_handling`/`proxy`; kept as the one-flag default |
| `headless` | no | Default `false` (headful + live view). `true` = headless image |
| `start-url` | no | URL Kernel opens on creation |
| `profile-name` | no | Pre-existing Kernel profile (must already exist in the account) |
| `session-name` | no | Dashboard label, unique among active sessions |

## Example

Thin wrapper in this repo: [`.rwx/kernel-browser.yml`](../../.rwx/kernel-browser.yml).

```yaml
tasks:
  - key: install
    use: code
    run: npm ci

  - key: e2e
    use: install
    call: elviskahoro/kernel-browser 1.0.1
    with:
      kernel-api-key: ${{ vaults.kernel-browser.secrets.KERNEL_API_KEY }}
      command: npx playwright test
```

Node tests must connect over CDP instead of launching: point Playwright at the Kernel browser, e.g. in a fixture/global setup `chromium.connectOverCDP(process.env.KERNEL_CDP_WS_URL)` (or set `launchOptions`/`connectOptions` equivalents), and skip `webServer`/browser downloads in CI. Python: `connect_over_cdp(os.environ["KERNEL_CDP_WS_URL"])` (pytest-playwright: override the `browser` fixture).

## Vault setup (one-time)

Create the shared vault in the RWX org (unlocked, so `rwx run` works for local dispatch; restrict by repository permissions):

```bash
rwx vaults create --name kernel-browser --unlocked --repository-permission 'elviskahoro/<repo>:**'
rwx vaults secrets set --vault kernel-browser KERNEL_API_KEY=<key-from-dashboard.onkernel.com>
```

Then grant each adopting repo: `rwx vaults access allow --vault kernel-browser --repository-slug <owner>/<repo> --repository-branch-pattern '**'`. The vault must be readable from the repos/refs that call this package.

## Publishing a new version

From this directory, bump `package.version`, then:

```bash
bash test-helpers.sh          # mock-API test of the embedded helper
rwx packages build --publish
```

Test an unpublished build by calling its digest: `rwx packages build` prints the digest, and `call: <digest>` in a workflow runs it.
