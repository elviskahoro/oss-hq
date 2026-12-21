# prompts/

Three kinds of content live here:

- **`conductor/`** — the canonical, cross-repo **Conductor prompts**. These are
  the standardized prompts this repo owns; other repos install them into their
  own `.conductor` settings (see below). Never edit a repo's installed TOML
  copy by hand — edit the `.md` here and re-run the installer.
- **Top-level `*-handoff.md` / `*-research.md` files** — point-in-time session
  artifacts (agent handoffs, decision research) kept for reference. They are
  not installable prompts and follow no schema.
- **Top-level reusable prompts** (e.g. `rwx-dagger-migration.md`,
  `roborev-pullfrog-code-review-vault-migration.md`,
  `roborev-pullfrog-adopt-pipeline.md`) — durable,
  repo-agnostic prompts you paste into an agent in another repo. Maintained here
  as references; not installed into `[prompts]` slots and not covered by the
  installer's drift check.
  Others: `rwx-notification-dispatch.md` (add an RWX notification dispatch
  definition from the oss-hq template).
  `rwx-create-pull-request.md` (open pull requests from an RWX run; sample
  `.rwx/update-rwx-packages.yml`).
  `rwx-cloudflare-image.md` (build natively on RWX and push to the
  Cloudflare container registry via the `elviskahoro/cloudflare-image`
  package; sample `.rwx/cloudflare-image.yml`).
  `rwx-kernel-browser.md` (run Playwright/Puppeteer browser tests on RWX
  against a fast Kernel cloud Chromium session via the
  `elviskahoro/kernel-browser` package, no local browser download;
  sample `.rwx/kernel-browser.yml`).
  `rwx-kernel-browser-oss.md` (the same tests against Kernel's open-source
  browser image from kernel/kernel-images, self-hosted in-task via the
  `elviskahoro/kernel-browser-oss` package — no API key;
  sample `.rwx/kernel-browser-oss.yml`).

## Why this exists

Conductor reads custom prompts only from a repo's
`.conductor/settings.toml` / `.conductor/settings.local.toml` `[prompts]`
table, and TOML has no include mechanism — so a prompt used in multiple repos
must be copied into each one. gtm-sdk did that by hand (the prompt embedded in
`.conductor/settings.local.toml`) and the copies drifted: the TOML still
instructed `git roborev review --wait` after gtm-sdk#921 had fixed the `.md`
source to call the `roborev` executable directly (git aliases don't exist in
cloud sandboxes).

The convention here fixes both halves:

1. **One canonical source** — `prompts/conductor/<slot>.md`, reviewable and
   diffable like any code.
2. **A mechanical installer** — `scripts/install-conductor-prompts.py` copies
   the `.md` text into a target repo's settings file (comments and unrelated
   settings preserved verbatim, via tomlkit), and `--check` fails CI when an
   installed copy drifts from its source.

## Slot mapping

Conductor's settings schema defines exactly six prompt slots
(`settings.repo.schema.json` → `[prompts]`). A file's kebab-case stem maps to
the slot's snake_case key:

| File in `conductor/`        | Conductor `[prompts]` slot | Purpose                          |
| --------------------------- | -------------------------- | -------------------------------- |
| `create-pr.md`              | `create_pr`                | The "create PR" action           |
| `code-review.md`            | `code_review`              | The code review action           |
| `fix-errors.md`             | `fix_errors`               | The fix-errors action            |
| `rename-branch.md`          | `rename_branch`            | The rename branch action         |
| `resolve-merge-conflicts.md`| `resolve_merge_conflicts`  | The merge-conflict resolution    |
| `general.md`                | `general`                  | Appended to every agent session  |

`create-pr.md` (ported from gtm-sdk) and `resolve-merge-conflicts.md` exist
today. Add the others the
same way when needed: drop the `.md` in `conductor/`, run the installer.

## Installing into another repo

From a checkout of this repo:

```bash
# into the target's committed, shared .conductor/settings.toml (recommended)
uv run scripts/install-conductor-prompts.py --repo /path/to/target-repo

# into the target's local-only .conductor/settings.local.toml instead
uv run scripts/install-conductor-prompts.py --repo /path/to/target-repo --local
```

From inside the target repo (the script path must be absolute — `uv run`
resolves it against the current directory, not `--project`; and
`--no-project --with tomlkit` skips the full dependency sync, since
tomlkit is the installer's only third-party import):

```bash
uv run --no-project --with "tomlkit>=0.15.1" \
    /path/to/oss-hq/scripts/install-conductor-prompts.py
```

For a repo with no committed `.conductor` settings, print a pasteable block
and drop it into the settings file by hand:

```bash
uv run scripts/install-conductor-prompts.py --print
```

The printed block carries a generated-copy comment header so a pasted copy
still has provenance — and that repo should add the same `--check` step to
its own CI, since a pasted copy can otherwise drift just as silently as a
hand-edited one.

This repo installs its own prompts into `.conductor/settings.toml`
(self-hosting), and CI (`conductor-startup-script-cloud checks` workflow) runs
`uv run scripts/install-conductor-prompts.py --check` on every push/PR so the
installed copy can never silently drift. Consuming repos can add the same
one-line check.

Constraint: prompt bodies cannot contain `'''` (the installer embeds them in
TOML literal multiline strings). The script rejects such a file loudly.

Ownership: the `[prompts]` table header carries a generated-copy comment.
Tables with that marker are installer-managed — mirrored exactly, so a
source `.md` that is deleted or renamed has its installed key flagged by
`--check` and removed on the next install. A pre-existing `[prompts]` table
*without* the marker is treated as a guest: the installer adds/updates its
own keys but never removes foreign ones, and `--check` skips the removal
sweep for them — though it does print a note for slot-named keys with no
matching source, since those are either hand-written prompts or leftovers
from a removed source.

## Editing a prompt

1. Edit `prompts/conductor/<slot>.md` here — this is the only place to edit.
2. Re-run the installer against this repo (`uv run scripts/install-conductor-prompts.py`)
   and every consuming repo you care about.
3. Commit both together; the `--check` in CI catches anything forgotten.

## What was standardized from gtm-sdk's version

`create-pr.md` is ported from gtm-sdk's `prompts/conductor/create-pr.md`
(including its gtm-sdk#921 fix) with these changes so it works in any repo:

- Roborev runs only through the dispatch-only RWX pipeline
  (`rwx run .rwx/roborev.yml --wait`), never as a local `roborev` or `pi`
  invocation; the sandbox has neither and needs no `AI_GATEWAY_API_KEY`.
- Roborev reviews are always blocking, never fire-and-forget: the
  pipeline blocks (`--wait`) and fails closed, so a missing verdict is never
  treated as clean.
- Relative skill links (`../cli-roborev-guide/SKILL.md`,
  `../trunk-cli-guide/SKILL.md`) became "consult the repo's guide skill if it
  ships one" — the links were dead outside gtm-sdk.
- The "Integration with other skills" table was dropped: every entry linked to
  gtm-sdk-local skills.
- Claims of the form "this repo aliases… / this repo mirrors source layout…"
  became repo-conditional, and the test-mirroring example is generic. The
  merge-queue submission step was removed: the prompt ends at PR creation
  and never submits or merges.
- `AGENTS.md`/`CLAUDE.md` references became "the repo's agent instructions
  (AGENTS.md/CLAUDE.md)".
- The skill-announcement line ("I'm using the pr-pull-request-creator skill…")
  was dropped — it references gtm-sdk's skill-routing machinery.

Everything else — the why-over-what principle, the squash → roborev →
confirmation → push gate order, the description template, the closing-keyword
grep gate (with the gtm-sdk#609/#628 war story), anti-patterns, examples,
pitfalls — carries over unchanged.

## Helper scripts

Prompts contain no multi-line shell; they name helpers in `scripts/conductor-prompts/` (see General Preferences, "Prompt helpers"). Change logic there, not in the prompt, and run `scripts/conductor-prompts/self-test.sh` (also run in CI).
