---
name: user-profile
description: Load and update the persistent user profile (~/.conductor/user-profile.toml) for durable preferences — email signature, pronouns, profile links, default from-address, and formatting invariants. Use at session start before drafting outbound mail, when the user states a standing preference, or when resolving which sender identity to use.
---

# User profile (durable preferences)

Cloud agents start with no memory of what the user taught in prior sessions. Standing preferences (signature, sender, hyperlink rules) belong in a **profile record** loaded at session start, not in ad hoc skills the user must request one-by-one.

## Where it lives

| Piece | Location |
| --- | --- |
| Profile record | `~/.conductor/user-profile.toml` (override with `CONDUCTOR_USER_PROFILE`) |
| Seed import | `seeds/user-profile-learned.toml` in this repo |
| Session block | `python3 ci/user_profile.py context` or helper `user-profile-context` |
| This skill | `skills/user-profile/SKILL.md` |

With Conductor **Sync files** enabled, the profile on the user's Mac syncs into sandboxes; agents read the same file in every workspace.

## Fields

- `default_from_address` — resolve **From** before drafting; never guess from a name fragment at send time.
- `pronouns_line` — optional line for signatures or introductions.
- `signature_block` — multiline sign-off (include linked name / profile links as the user prefers).
- `profile_links` — labeled URLs (LinkedIn, GitHub, …) for signatures and intros.
- `formatting_invariants` — standing rules (e.g. hyperlinks not bare URLs, blank line before signature).

## Session start (email and outbound comms)

Before drafting or sending mail:

1. Run `user-profile-context` (or `python3 ci/user_profile.py context` from an oss-hq checkout).
2. If output is present, treat it as authoritative for signature, sender, links, and formatting unless the user overrides **in this session**.
3. Call `resolve_from_address` behavior: use `default_from_address` when set; if multiple identities exist in the mail tool schema and the profile has no default, **ask once before drafting** — never infer at send time.

Pair with email-drafting guidance (reply headers, approval on the final draft) in sibling agent docs issues; this skill owns **what** to remember, not the full reply template.

## Save reflex (same turn, no prompt)

When the user states a **durable** preference, persist it immediately and confirm in one line.

**Durable** (save): cues like *always*, *never*, *from now on*, *every email*, *my signature*, *my address*, *pronouns are*, *use … as my from*.

**One-off** (do not write to profile): task-scoped instructions (*for this email*, *today only*, *in this reply*).

Steps:

1. Detect durability (`ci.user_profile.is_durable_preference` or the cues above).
2. Update the correct field in `~/.conductor/user-profile.toml` (read, merge, write via `ci/user_profile.py` or edit TOML directly).
3. Reply briefly: e.g. `Saved default from-address to your profile.`

Do **not** wait for "create a skill for this" — skills are for reusable workflows; the profile is for personal defaults.

## Seeding learned preferences

To import the repo's example hyperlink + signature seed without re-teaching:

```bash
python3 /path/to/oss-hq/ci/user_profile.py seed /path/to/oss-hq/seeds/user-profile-learned.toml
```

Edit addresses and links in the seed copy before merging on a real machine.

## Sender rule (summary)

| Situation | Action |
| --- | --- |
| Profile has `default_from_address` | Use it before drafting |
| User names an address this turn | Use that address; update profile if the utterance was durable |
| Multiple tool identities, no default | Ask which address **once before drafting** |
| Send time ambiguity | Stop and ask — never guess from a display name fragment |