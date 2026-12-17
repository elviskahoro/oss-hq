---
name: entire-trail
description: Use when creating, listing, showing, or linking Entire trails for this repo (gh/elviskahoro/oss-hq). Trigger on requests to make a trail, start tracking work as a trail, publish a branch as a trail, or check existing trails.
---

# Entire trails

A project trail is a work item spanning repos and branches. Each change is one branch in one repo.

## Setup notes

- Trail commands talk to entire.io and read the login from the OS keyring (the macOS Keychain). Run them unsandboxed. If the error says the Keychain is inaccessible or the network is blocked, the sandbox blocked it. The user is not logged out. Do not run `entire login`.
- Read exact flags with `entire agent-help trail <subcommand>` before running anything. Do not guess flags.

## Ground rules

- `entire trail create` publishes the branch to the remote. Confirm title, intent, and branch with the user first.
- Auto-merge is off by default. Pass `--auto-merge` only when the user asks. If create or link prints that auto-merge is on, tell the user. Switching it off is always fine.
- Project trails and changes are numbered separately. `<P>` is a project trail. `<repo>/<n>` is a change. Never pass one where the other is expected.
- Do not pass Entire URLs to commands. Map the path after the host to a selector:
  - `<forge>/<project>/-/trails/<P>/changes/<repo>/<n>` -> change `<repo>/<n>`
  - `<forge>/<project>/<repo>/-/trails/<P>/changes/<n>` -> change `<repo>/<n>`
  - `<forge>/<project>/<repo>/trails/<n>` -> change `<repo>/<n>`
  - `<forge>/<project>/-/trails/<P>` -> project trail `<P>`
- Add `--project gh/<owner>` unless the project is origin's owner.
- Feedback on a trail goes in `entire trail finding`, not `entire trail comment`. Comments are for people.
- This skill does not commit. The user decides when to commit.

## Commands

Create (the repo is auto-detected from origin as `gh/elviskahoro/oss-hq`; use `--repo` or `--project` only for another repo):

```bash
entire trail create --title "<title>" --intent "<intent>"
```

Options:

- `--branch <name>`: use an existing branch. Default is the current feature branch. On the base branch it derives a new branch from the title.
- `--no-branch`: intent only, no branch published. Needs repo write access.
- `--type bug|feature|task`
- `--priority urgent|high|medium|low|none`
- `--checkout`: switch to the published branch afterwards.
- `--json`: raw JSON output.

If linking fails after a branch was given, retry with `entire trail link`. Do not run create again, or you get a second trail.

List and show:

```bash
entire trail list --project gh/elviskahoro
entire trail show
entire trail show <repo>/<n>
```

Update intent:

```bash
entire trail update --intent "<new intent>"
```

Link an existing remote branch to a project trail:

```bash
entire trail link
```

Check `entire agent-help trail link` for `--branch`, `--base`, and `--branch-action` before running.

## Verify

After create, run `entire trail show`. Report the trail URL it prints, as a full URL.
