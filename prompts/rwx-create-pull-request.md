# Prompt: open pull requests automatically from an RWX run

> Paste everything below the line into an agent working in the target repo, or link it:
> https://github.com/elviskahoro/oss-hq/blob/main/prompts/rwx-create-pull-request.md
> It is repo-agnostic. Do not edit it per repo.

---

## Goal

Add an RWX run definition that makes a routine change (dependency bump, generated file, package update) and opens a pull request, or updates the existing one, with `github/create-pull-request`.

Sources:

- Tutorial: https://www.rwx.com/blog/automatically-creating-github-pull-requests (its package versions are old)
- `rwx docs pull /packages/github/create-pull-request`
- `rwx docs pull /guides/github-automation`
- Sample: `.rwx/update-rwx-packages.yml` in `elviskahoro/oss-hq`

## Pattern

1. `git/clone` with `preserve-git-dir: true`. Private repos also need `github-token`.
2. A task that `use`s the clone and changes files. Do not commit or push; the package does that. Set `cache: false` if the result depends on anything outside the repo.
3. `github/create-pull-request`, which `use`s that task, with `github-token`, `branch-prefix`, `pull-request-title` and `pull-request-body`. Optional: `draft`, `reviewers`, `enable-auto-merge`.

`branch-prefix` identifies the existing pull request, so keep it stable and unique per workflow. To put task output in the body, write it to `$RWX_VALUES/<name>` and read `${{ tasks.<key>.values.<name> }}`.

## Token

The token must come from a **private GitHub App** stored in an RWX vault, with repository permissions Contents (read and write) and Pull requests (read and write), installed on the target repo. Reference it as `${{ vaults.<vault>.github-apps.<app-slug>.token }}`. The default RWX GitHub App cannot create pull requests.

In the `elviskahoro` RWX organization, use the generic vault `rwx-pr-opener` and app `rwx-pr-opener-elviskahoro`. The vault is locked: add the target repo's `main` to its repository permissions and install the app on that repo. Both need the user's approval.

Creating, permitting or installing an app is a human step. If no suitable app exists, stop and ask. Never substitute a personal access token or print a token.

## Steps

1. Read the repo's `AGENTS.md` / `CLAUDE.md`; they override this prompt. Check `rwx whoami` and use the token for the repo owner's organization.
2. Write `.rwx/<name>.yml` from the sample. Change the clone URL, vault, app, change task, branch prefix and title. Get current versions with `rwx packages list`.
3. Start with an `on.cli` trigger only. Add a `cron` trigger only if asked; its `init` must also set `commit-sha`.
4. Follow the repo's PR body rules in `pull-request-body` (for example an issue link or `No issue: <reason>`).
5. `rwx lint .rwx/<name>.yml`.
6. Test the change without opening a pull request: `rwx run .rwx/<name>.yml --target <change-task> --wait`.
7. A full run opens a real pull request. Do it only with the user's approval.

## Done when

- Lint is clean and the targeted run succeeded.
- You reported whether the full run (and so the app's permissions) was tested.
