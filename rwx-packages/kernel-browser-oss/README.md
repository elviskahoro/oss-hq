# elviskahoro/kernel-browser-oss

The self-hosted variant of [`elviskahoro/kernel-browser`](../kernel-browser/README.md): instead of Kernel's hosted API (no key, no vault, no per-session cost), it runs the open-source browser from [kernel/kernel-images](https://github.com/kernel/kernel-images) — the Chrome-for-Testing build their Dockerfiles pin (155.0.8059.84 at time of writing) — in the RWX task itself.

The env contract is **identical** to the hosted package, so a suite switches variants by changing the run's base + call, not test code:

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

Bundled helpers (`connect.py`, `connect.mjs`, plus `fetch_cdp.py` / `download_chrome.py`) are written to `$KERNEL_BROWSER_LIB` = `<workspace>/.kernel-browser/lib/` in the test task. Env provided to `command`: `KERNEL_CDP_WS_URL` (`ws://127.0.0.1:<cdp-port>/devtools/browser/<id>`), `KERNEL_SESSION_ID` (`oss-<pid>`), `KERNEL_CHROME_VERSION`, `KERNEL_BROWSER_LIB`, `KERNEL_ARTIFACT_DIR` (`$RWX_ARTIFACTS/kernel-browser`). Outputs (values): `session-id`, `chrome-version`, `cdp-port`, `start-ms`. The CDP URL is never logged. Chromium is stopped and its profile deleted on exit/failure/signal.

## The two sources

| `source` | Default | How the browser arrives |
| --- | --- | --- |
| `image` | yes | The run's `base.image` **is** `onkernel/chromium-headless@<digest>` (public Docker Hub image from kernel-images; ~908MB, cached by RWX like any base). The package finds `chromium` in it (`/usr/bin/chromium` → `/opt/chrome-for-testing/chromium`). Zero browser download. |
| `download` | no | Fetch the pinned Chrome-for-Testing zip from `storage.googleapis.com/chrome-for-testing-public` — the exact artifact kernel-images unpacks to `/opt/chrome-for-testing` — into `<workspace>/.kernel-browser/chrome-download/`. Use on a base you cannot change **that already has Chrome's system libraries** (the deb-deps list in kernel-images' Dockerfile: libnspr4, libnss3, libatk*, libgtk-3-0, …); tooling fails with the missing list otherwise. Proven live on the kernel image base. |

Either way the launch mirrors kernel-images' `chromium-launcher` core flags (`--headless=new`, `--remote-allow-origins=*`, `--user-data-dir=<profile>`, `--password-store=basic`, `--no-first-run`, CDP port = their internal 9223 by default) plus container necessities (`--disable-dev-shm-usage`; `--no-sandbox` when running as root). Deliberate divergences, documented in the manifest: no supervisord, no ncat 9222 proxy, no pulseaudio/X11/live-view stack (the headless image carries them for its hosted runtime; neither is needed for CDP tests).

Trade-off vs hosted: you lose stealth proxies, managed auth, profiles, and live view; you gain no key/quota/cost and a browser that is bit-identical to Kernel's own image builds. The headful image (`onkernel/chromium-headful`, ~1.1GB) needs its X/desktop stack and is not supported by this package — headless CDP only.

## Caller contract

- Call the package **last**, with `use:` on the task that installed the caller's dependencies (their own Playwright package — this package installs none).
- With `source=image`, the run's base is the kernel image: your other tasks (clone, install) run in it too. It is Ubuntu 22.04 + Node 22 + global playwright-core/patchright, root user, `config: none` recommended (its entrypoint/supervisord stack is bypassed by RWX task execution; apt works as root). `git`/`curl` are not guaranteed — keep an apt `system` task ahead of `git/clone` like the wrapper does.
- With `source=download`, any base with `python3` works; the zip (~150MB) downloads per uncached run.
- Base needs `python3` (stdlib-only helpers; the package does not apt-install it — unlike the hosted variant there is no apt fallback because non-root bases cannot apt, and image-mode bases are root/ubuntu).
- Bump the browser deliberately: new digest in `base.image` (tags on Docker Hub are short SHAs of kernel-images `main`), or new `chrome-version` for download mode.

## Parameters

| Parameter | Required | Notes |
| --- | --- | --- |
| `command` | yes | Shell script run with the browser env |
| `source` | no | `image` (default) or `download` |
| `chrome-version` | no | Download mode only. Default `155.0.8059.84` (kernel-images' pin) |
| `chromium-path` | no | Explicit binary; empty = auto-detect |
| `cdp-port` | no | Default `9223` (kernel-images' internal port) |
| `extra-chromium-flags` | no | Space-separated, appended to the launch |

## Example

Thin wrapper in this repo: [`.rwx/kernel-browser-oss.yml`](../../.rwx/kernel-browser-oss.yml). Shape:

```yaml
base:
  image: onkernel/chromium-headless@sha256:<digest>  # pin by digest
  config: none

tasks:
  - key: system
    run: apt-get -y update && apt-get -y install curl git jq python3

  - key: code
    use: system
    call: git/clone 2.4.1
    with: { repository: https://github.com/you/your-app.git, ref: ${{ init.ref }} }

  - key: install
    use: code
    run: npm ci   # your deps; no browser download needed

  - key: e2e
    use: install
    call: elviskahoro/kernel-browser-oss 1.0.2
    with:
      command: npx playwright test
```

## Publishing a new version

From this directory, bump `package.version`, then:

```bash
bash test-helpers.sh          # mock-CDP test of the embedded helpers
rwx packages build --publish
```

Test an unpublished build by calling its digest: `rwx packages build` prints the digest, and `call: <digest>` in a workflow runs it.
