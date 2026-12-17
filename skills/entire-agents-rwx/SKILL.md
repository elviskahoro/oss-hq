---
name: entire-agents-rwx
description: Run Entire self-hosted Trail Agents (review agents) on RWX with a Claude subscription token. Use when adding or debugging the entire-agent cron pipeline, creating a self-hosted agent, rotating its secrets, or a queued agent run is never claimed.
---

# Entire self-hosted Trail Agents on RWX

[`.rwx/entire-agent.yml`](../../.rwx/entire-agent.yml) runs `entire project agent serve --once` every 5 minutes (cron) or on demand (`rwx run .rwx/entire-agent.yml --wait`). It claims at most one queued review job for project `et/elvis`, runs Claude Code read-only (`--restricted`: Read/Grep/Glob, no hooks or MCP), posts findings on the trail and exits 0, also when no job is queued.

## Constraints

- Only Entire-native projects (`et/...`) work. GitHub mirrors (`gh/...`) and their service accounts do not. Today only `et/elvis/sa-trail-test` is wired up.
- Needs `entire` >= 0.14.1 (0.12.1 has no `project agent`). The pipeline installs a pinned release into `~/.local/bin`; `/usr/local/bin` is read-only on RWX.
- Custom agents run only once the project's payer is enrolled in billing. Presets run on free credit.
- Self-hosted supports `harness: claude` only, as far as the docs show.

## Secrets (vault `entire-agent`)

| Secret | What | Notes |
| --- | --- | --- |
| `ENTIRE_TOKEN` | Secret of service account `cloud-agent` (`svc_01M919SGXSD1WJYYF99984JMJ1`), prefix `ent_svc_` | 90-day expiry; a service account holds two live secrets for rotation. A secret of another service account silently never claims jobs ("Waiting for Claude jobs..."). |
| `CLAUDE_CODE_OAUTH_TOKEN` | Claude subscription token from `claude setup-token` | Check Anthropic's terms for unattended CI use; subscription rate limits apply. The browser step prints a `code#state` string first; that is not the token (`sk-ant-oat01-...`). |

The vault is **unlocked on purpose** (decision by the owner). It was locked to `oss-hq:main`, which rejected `rwx run` because CLI runs have no branch. Unlocked, any branch or CLI run in this org can read both secrets. Do not re-lock without replacing manual runs. Vault link: see [`rwx-vault-link`](../rwx-vault-link/SKILL.md).

Rotate: `entire sa secret create svc_... > f`, `rwx vaults secrets set --vault entire-agent "ENTIRE_TOKEN=$(cat f)"`, delete `f`, then `entire sa secret delete svc_... <secret-id>` for the old one. Tokens issued from a deleted secret live up to 10 minutes.

## Add a self-hosted agent

Service-account tokens cannot create agents (404 "Project not found"). Log in as a person first ([`entire-device-login`](../entire-device-login/SKILL.md)), then:

```bash
P=et/elvis
entire api --to cell /api/v1/agents/models | jq          # model ids
entire api --to cell "/api/v1/$P/agents" -X POST -H "Idempotency-Key: $(uuidgen)" --input agent.json
```

`agent.json`: `name`, `description`, `runs_on: self_hosted`, `harness: claude`, `model`, `instructions`, `timeout_ms`, `signal {value_type: boolean, polarity: lower_is_better}`, `repository_ids` (from `entire repo list --project $P --json`), `triggers [{id: push, kind: push, when: ready, branches: [], paths: []}]`, `is_enabled: true`. Omit `environment_id`; the first self-hosted agent creates the environment. The API is internal and may change (`entire api --to cell /api/v1/openapi.json`).

Then, from a checkout of the repo to review (`entire repo clone et/elvis/<repo>`): `entire project agent setup --service-account svc_... -y`. This authorizes all self-hosted agents in the environment, not one.

## Test

Push a branch to the Entire repo, `entire trail create --title ... --type task --base main`, then `entire project agent run list` and `entire trail finding --repo et/elvis/<repo> --branch <b>`. Retry a failed run with `entire project agent run retry <id>`. Claude Code must be authenticated where the worker runs; on a plain sandbox it fails with "claude review failed: subprocess failed (output withheld)".

## Known issues

- The cron fires twice per tick (GitHub and Entire VCS providers); one run fails "vault is locked" (#292).
- Related: the startup script installs the latest `entire` (#290).
