---
name: pullfrog-kilo-setup
description: Use when configuring Pullfrog to run on the Vercel AI Gateway (model waterfall) via its OpenAI-compatible provider, choosing a model, or debugging a Pullfrog run that cannot reach the model.
---

# Pullfrog + Vercel AI Gateway (OpenAI-compatible endpoint, model waterfall)

Pullfrog runs on RWX (`.rwx/pullfrog.yml`) with `INPUT_MODEL: openai-compatible/byok`. Settings are RWX vault values in the `code-review` vault, shared with roborev, so switching or reordering models needs no repo change.

| Pullfrog env | Source |
|---|---|
| `OPENAI_COMPATIBLE_BASE_URL` | fixed `https://ai-gateway.vercel.sh/v1` in the package |
| `OPENAI_COMPATIBLE_API_KEY` | `vaults['code-review'].secrets.AI_GATEWAY_API_KEY` (exported in `run:`, not `env:`, so Semgrep's workflow-env-secret passes) |
| `OPENAI_COMPATIBLE_MODEL` / `_CONTEXT` / `_MAX_OUTPUT` | per attempt from `vaults['code-review'].vars.GATEWAY_MODELS`, lines `id|context|max-output|timeout-seconds`; limits must be the model's real ones |

Waterfall: models are tried in order, 2 attempts each, until one returns a verdict with the run nonce; 1800s budget for starting new models. Order: free models first, paid `deepseek/deepseek-v4.1-flash-1017` last. Rank candidates with https://providers.dottxt.ai/llms.txt (tool-call reliability; free variants are their own pool, request `:free` ids).

Reference implementation: elviskahoro/gtm-sdk `.rwx/pullfrog.yml` and `.rwx/roborev.yml`.

## Troubleshooting

| Symptom | Cause |
|---|---|
| Empty `AI_GATEWAY_API_KEY` on PR runs | the repo has no grant on the `code-review` vault for `main`, `refs/pull/**`, `refs/heads/**` |
| "agent did not call set_output" | model too weak or limits wrong; check `GATEWAY_MODELS` limits; the next model in the list is tried automatically |
| `GH_TOKEN` 403 on a private repo | vault GitHub App not installed there; use RWX `github.token` |

## Do not wait on Pullfrog

Always fix every other failing CI/CD check first. Never wait on Pullfrog: its result is reset on every push, so waiting on it is wasted. Fix the other failures, push, and let Pullfrog re-run against the final state.
