# elviskahoro/cloudflare-image

Builds an OCI container image natively on RWX from the caller's tasks and pushes it to the [Cloudflare managed container registry](https://developers.cloudflare.com/containers/guides/image-management/) as `registry.cloudflare.com/<account-id>/<repository>:<tag>`.

Native RWX build: no Dockerfile, no `docker build`. The caller does all app-specific work (clone, install, compile) in tasks before calling this package; the package stamps the image config (`$RWX_IMAGE/command`, optional `user`) and pushes the resulting image task with `rwx image push`, authenticating to Cloudflare with short-lived credentials minted from the caller's API token via the Cloudflare API (`POST /accounts/{id}/containers/registries/{domain}/credentials` — the endpoint `wrangler containers registries credentials` wraps, called directly so no Node/Wrangler install is needed in the `config: none` build base). The long-lived Cloudflare API token is only used to mint those credentials and never talks to the registry.

Because a package cannot read vaults itself, the caller passes the Cloudflare credentials (and account ID) as parameters — from a vault, as roborev/pullfrog do.

## Caller contract

- The run's `base` is the image you want to build **from**, with `config: none` (native image builds need it; see the [RWX image guide](https://www.rwx.com/docs/guides/build-container-images)).
- Clone the app and install/compile it in tasks before the package call. The filesystem the package stamps (`$RWX_IMAGE/command`) is the accumulated filesystem of its `use:` chain, so call the package with `use:` pointing at your last build task.
- `command` is the container's default command (e.g. `node server.js`, `/usr/bin/my-server`). Keep build/push tooling out of the image: the push runs in the package's own task, not the `image` task.
- Outputs: `image-ref` (`registry.cloudflare.com/<account-id>/<repository>:<tag>`) and, when `rwx image push` reports one, `image-digest-ref` (`.../<repository>@sha256:<digest>`) — the digest-pinned form Cloudflare Containers' `durable_object` scheduling policy requires.

## Parameters

| Parameter | Required | Notes |
| --- | --- | --- |
| `cloudflare-account-id` | yes | Account that owns the registry |
| `cloudflare-api-token` | yes | From a vault. Needs permission to generate registry credentials for the account (Workers/Containers edit) — the token `wrangler login`/CI would use |
| `repository` | yes | e.g. `my-app` |
| `tag` | yes | e.g. a commit SHA or version |
| `command` | yes | Written to `$RWX_IMAGE/command` |
| `user` | no | Written to `$RWX_IMAGE/user` when set |
| `registry-host` | no | Default `registry.cloudflare.com`; override only for a custom registry domain |
| `rwx-cli-version` | no | Default `v3.36.1` (installed in the push task only) |
| `rwx-access-token` | no | Service-account token with `image:access` (+ `vault:unlock` per vault used to build) when building from a locked vault. Empty = the task's default token |

## Example

Thin wrapper in this repo: [`.rwx/cloudflare-image.yml`](../../.rwx/cloudflare-image.yml). Shape:

```yaml
base:
  image: node:24.11.0-trixie-slim
  config: none

tasks:
  - key: code
    call: git/clone 2.4.1
    with:
      repository: https://github.com/you/your-app.git
      ref: ${{ init.commit-sha }}

  - key: install
    use: code
    run: npm ci --omit=dev
    filter: [package.json, package-lock.json]

  - key: cloudflare-image
    use: install
    call: elviskahoro/cloudflare-image 1.0.0
    with:
      cloudflare-account-id: ${{ vars.CLOUDFLARE_ACCOUNT_ID }}
      cloudflare-api-token: ${{ secrets.CLOUDFLARE_API_TOKEN }}
      repository: my-app
      tag: ${{ init.commit-sha }}
      command: node server.js
      user: node
```

## Vault setup (one-time)

Create a vault in the RWX org (unlocked, or locked with a service account passed as `rwx-access-token`) holding:

- `CLOUDFLARE_API_TOKEN` — Cloudflare API token scoped to the account, with Workers/Containers permissions sufficient to generate registry credentials (`wrangler containers registries credentials`).
- `CLOUDFLARE_ACCOUNT_ID` as a var (not secret) if you prefer, or pass it per-call.

The vault must be readable from the repos/refs that call this package.

## Publishing a new version

From this directory, bump `package.version`, then:

```bash
rwx packages build --publish
```

Test an unpublished build by calling its digest: `rwx packages build` prints the digest, and `call: <digest>` in a workflow runs it.
