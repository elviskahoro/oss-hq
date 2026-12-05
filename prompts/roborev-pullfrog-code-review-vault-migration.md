# Migration prompt: roborev/pullfrog `roborev`/`pullfrog` vaults -> `code-review` vault (model waterfall)

> Paste everything below the line into an agent working in the target repo.
> It is repo-agnostic. Do not edit it per repo; the agent discovers the repo.

---

## Goal

This repo's `.rwx/roborev.yml` and `.rwx/pullfrog.yml` still read the old RWX
vaults `roborev` / `pullfrog` (`KILO_*` vars, `KILO_API_KEY`) and call the
packages at 1.x. Those vaults were deleted. Move both wrappers to:

- the `code-review` RWX vault (Vercel AI Gateway),
- packages `elviskahoro/roborev 2.0.2` and `elviskahoro/pullfrog 2.0.1`, which
  try an ordered model list (free models first, paid
  `deepseek/deepseek-v4.1-flash-1017` last) and fall through on a failed
  preflight, error or missing verdict.

Source of truth: oss-hq `.rwx/roborev.yml`, `.rwx/pullfrog.yml`,
`rwx-packages/`, and `skills/pullfrog-kilo-setup/SKILL.md`. Read the oss-hq
wrappers first and copy their shape; change only the repo name, clone URL and
repo-specific values (`review-guidelines`, concurrency pool ids).

## Steps

1. **Auth.** `rwx whoami`. Tokens are org-scoped: export the
   `RWX_ACCESS_TOKEN_<OWNER>` matching the repo owner as `RWX_ACCESS_TOKEN`.
   Never print a token or secret value.
2. **Find the old config.** `grep -rn "vaults\.\(roborev\|pullfrog\)\|KILO_\|GATEWAY_.*OVERRIDE" .rwx .roborev.toml AGENTS.md CLAUDE.md skills docs 2>/dev/null`.
3. **Wrappers.** In `.rwx/roborev.yml` and `.rwx/pullfrog.yml`:
   - bump to `elviskahoro/roborev 2.0.2` / `elviskahoro/pullfrog 2.0.1`;
   - replace all `kilo-*` / override params with exactly:
     ```yaml
     gateway-models: ${{ vaults['code-review'].vars.GATEWAY_MODELS }}
     gateway-api-key: ${{ vaults['code-review'].secrets.AI_GATEWAY_API_KEY }}
     ```
   - pullfrog's `github-token` becomes
     `${{ vaults['code-review'].github-apps.rwx-automation-elviskahoro.token }}`;
   - pool conditions use `vaults['code-review'].vars.PULLFROG_POOL_CAPACITY`.
   Packages are private to the `elviskahoro` RWX org; a repo in another org
   needs its own publish from oss-hq `rwx-packages/`.
4. **`.roborev.toml`.** Set `agent = "pi"` and
   `model = "vercel/deepseek/deepseek-v4.1-flash-1017"` (the `vercel/` prefix is
   required; the package overrides the model per attempt).
5. **Vault access.** `rwx vaults show code-review`: the repo needs grants for
   `<owner>/<repo>:main`, `:refs/heads/**`, `:refs/pull/**`. Add missing ones
   with `rwx vaults access allow`. The vault must hold secret
   `AI_GATEWAY_API_KEY` and vars `GATEWAY_MODELS`, `PULLFROG_POOL_CAPACITY`. If
   the GitHub app `rwx-automation-elviskahoro` is not attached to the vault,
   stop and tell the user (UI-only step).
6. **Docs.** Replace mentions of the old vaults and `KILO_*` in `AGENTS.md`,
   `CLAUDE.md`, skills and PR templates with `code-review`, `GATEWAY_MODELS`,
   `AI_GATEWAY_API_KEY`.
7. **Verify.**
   - `rwx lint .rwx/roborev.yml .rwx/pullfrog.yml` must report 0 problems.
   - `rwx run .rwx/roborev.yml --wait`; confirm the log shows
     `verdict decided by <model>`. A `Review Passed` or findings are both fine;
     "no verdict from any model" is a failure to report.
   - For pullfrog, `rwx run .rwx/pullfrog.yml --init pr=<open PR number> --wait`.
8. **Ship.** Conventional-commit the change, open a PR whose body has
   `Closes #N`, `Refs #N` or `No issue: <reason>`, and no AI attribution lines.
   Do not push to the default branch.

## Reference: `GATEWAY_MODELS` format

One model per line: `id|context|max-output|timeout-seconds`, tried top to
bottom. Only the first model runs on a normal PR; the next runs only if it
fails (preflight error, timeout, or no verdict). Current list:
`nvidia/nemotron-3.5-lightning-free` (free, primary, ~50s per review),
then paid `deepseek/deepseek-v4.1-flash-1017` (last fallback). Tested and
rejected: `reflection/beam-free` (free tier ended, gateway returns 404),
`recursive/flint-v1.0` (too slow), `scaledown/toolcall` (fails the pi
preflight), `stealth/glyph-cluster` (needs paid gateway credits). Change
order or entries by editing the vault var; no repo change is needed. Rank new
candidates with https://providers.dottxt.ai/llms.txt (tool-call reliability;
free pools are separate) and probe the gateway with a tool-call request before
adding one. Limits must be the model's real context and max output.

## Troubleshooting

| Symptom | Cause |
|---|---|
| `vault code-review not found` / empty secret | repo lacks a grant on `code-review` for that ref |
| `Package ... not found` | the repo's RWX org has no copy of the package |
| `no verdict from any model` | every model failed preflight or returned no verdict; read the per-model log lines, check the gateway key and `GATEWAY_MODELS` limits |
| pullfrog `GH_TOKEN` 403 | the GitHub app is not attached to `code-review`, or not installed on that repo |
