# Adoption prompt: build on RWX and push to the Cloudflare container registry

> Paste everything below the line into an agent working in the target repo, or link it:
> https://github.com/elviskahoro/oss-hq/blob/main/prompts/rwx-cloudflare-image.md
> It is repo-agnostic. Do not edit it per repo.

---

## Goal

This repo's app needs a container image in the Cloudflare managed registry (`registry.cloudflare.com/<account-id>/<repository>:<tag>`) for Cloudflare Containers. Build it natively on RWX (no Dockerfile, no `docker build`) and push it with the private org package **`elviskahoro/cloudflare-image`** (published 1.0.0, source in oss-hq `rwx-packages/cloudflare-image/`). The package stamps the image config from this repo's own build tasks and pushes with short-lived registry credentials minted from a Cloudflare API token, so the long-lived token never talks to the registry and no push tooling lands in the published image.

The package is private to the `elviskahoro` RWX org: this only works for repos whose RWX runs are in that org. For a repo in another org, stop and report — it needs its own published copy of the package (see the package README, "Publishing a new version").

## Steps

1. **Read first.** Read this repo's `AGENTS.md` / `CLAUDE.md`; repo instructions override this prompt. Read the package README (oss-hq `rwx-packages/cloudflare-image/README.md`, from `main`) — it is the contract. Check `rwx whoami`; on 403, export the `RWX_ACCESS_TOKEN_<OWNER>` that matches the repo owner as `RWX_ACCESS_TOKEN` (never print it).
2. **Check for existing work.** If `.rwx/` already calls `elviskahoro/cloudflare-image` or pushes to `registry.cloudflare.com`, stop and report what exists. Note which task builds the app (install/compile) — that task becomes the package call's `use:` anchor.
3. **Grant this repo access to the vault.** The shared vault `cloudflare-image` already exists (unlocked) holding `CLOUDFLARE_API_TOKEN` (secret) and `CLOUDFLARE_ACCOUNT_ID` (var). Allow this repo's runs to read it:

   ```bash
   rwx vaults access allow --vault cloudflare-image \
     --repository-slug <owner>/<repo> --repository-branch-pattern '**'
   ```

   Narrow the branch pattern only if the pipeline's refs are narrower. If this repo must not share the vault, create its own (`rwx vaults create --name <repo>-cloudflare-image --unlocked --repository-permission '<owner>/<repo>:**'`) and set the same two entries before continuing; substitute its name below.
4. **Copy the wrapper.** Start from oss-hq's thin wrapper `.rwx/cloudflare-image.yml` (read it from `main`, for example with `gh api repos/elviskahoro/oss-hq/contents/.rwx/cloudflare-image.yml -q .content | base64 -d`). Adapt:
   - `base.image` = this app's runtime base image. Keep `config: none` — a native RWX image build requires it, and the package's push tooling is built for that base (see Gotchas).
   - `code` task: clone this repo at the right ref. A `config: none` base has no `curl`/`jq`, which `git/clone` needs — keep the wrapper's apt `system` task ahead of it unless the base already ships them.
   - Replace/extend the `app` task with this repo's real install/build steps, filtered on the files that invalidate them (`filter:`), ending in whatever the container runs. Every build step must be an ancestor of the package call (`use:`), because the image is the accumulated filesystem of that chain.
   - `cloudflare-image` call: keep `use: <last build task>`, the pinned `elviskahoro/cloudflare-image 1.0.0`, and the vault wiring. Set `repository` (registry repo name), `tag` (defaults to the commit SHA via `init`), `command` (the container's default command), and `user` when the app must not run as root.
   - Trigger: keep the `cli` dispatch for on-demand runs; add this repo's normal trigger (push/release) the way its other pipelines do, carrying the commit SHA as `tag`.
5. **Validate.** `rwx lint .rwx/cloudflare-image.yml`. Do not write RWX YAML from memory (`rwx docs pull /migrating/rwx-reference`).
6. **Run it.** `rwx run .rwx/cloudflare-image.yml --wait --init repository=<repo>-wiring-test --init tag=test` first (proves wiring without touching the real tag), then with the real `repository`/`tag`. Success means the run is green and the image exists: `wrangler containers images list` (with a logged-in wrangler) shows `<repository>:<tag>`. A failure at the Cloudflare credentials step with code `9106` means bad/expired token, not a wiring bug.
7. **Wire the consumer.** Whatever deploys next (Wrangler config, `cf` config) reads the package outputs from the calling task: `tasks.<key>.values.image-ref` always, `tasks.<key>.values.image-digest-ref` when the CLI reported a digest. With Cloudflare's `durable_object` scheduling policy the Worker config must use the digest-pinned form `registry.cloudflare.com/<account-id>/<repository>@sha256:<digest>` — use `image-digest-ref`; the `default` policy accepts the tag form.
8. **Document it** in the repo's agent instructions: one short section naming the wrapper file, the package/version, the vault, and the test command from step 6.
9. **Open a PR** by the repo's PR workflow.

## Gotchas (learned live, do not rediscover)

- **Nothing push-only may be an ancestor of the `image` task.** Apt installs, the RWX CLI, and credential handling pollute the published image if they sit in the `use:` chain the image is built from. The package already keeps its tooling in a sibling push branch — do not "simplify" it into the build chain.
- **A `config: none` base has no curl, jq, or python3**, and a package call's internal install tasks do not inherit your `use:` chain (both observed live: `curl: command not found`). That is why the package installs its tooling inline in the push branch. In your own build tasks on such a base, install what you need in an early task first.
- **A package cannot read vaults itself.** The token and account ID are passed as parameters from the calling run's vault references — always wire them in the wrapper, never hardcode values.
- **Locked vault:** if the build reads a locked vault, pass `rwx-access-token` (a service account with `image:access` and `vault:unlock` for each vault used), or `rwx image push` runs without the permissions to read the image task.
- **Bumping the package:** wrappers pin `elviskahoro/cloudflare-image <version>`; bump deliberately and re-run step 6. `rwx packages update` in a run definition tracks the latest minor.

## Done when

- `rwx lint` is clean and both the wiring-test run and a real-tag run succeeded on RWX.
- The image is listed in the Cloudflare registry (`wrangler containers images list`).
- The wrapper, any consumer wiring, and the agent-instructions note are in the PR.
