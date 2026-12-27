---
name: email-drafting
description: Structure outbound mail and replies in chat — source headers and quoted original before the draft, repeat the header block on every revision, and prefer tool preview text over paraphrase. Use when drafting, revising, or showing mail for user approval before send.
---

# Email drafting (reply flow in chat)

Users review drafts in the conversation. A draft that omits who wrote what, to whom, or what message is being answered forces follow-up questions and makes revisions unreviewable on their own (signature-only fragments with no recipient context).

Load **`skills/user-profile/SKILL.md`** first for durable From-address, signature, links, and formatting. This skill owns **how** each draft is presented in chat, not personal defaults.

## First draft (replies)

Before the new body, show a fixed **source header block** and the **quoted original** in full:

```text
From: …
To: …
Cc: …
Date: …
Subject: …

--- quoted original ---
<full text of the message being answered, including prior thread context the user needs>
--- end quoted original ---

<your draft reply body>
```

Rules:

- Fill **From/To/Cc/Date/Subject** from the mail tool or thread metadata fetched this session — do not invent addresses or subjects.
- Include **Cc** when present on the source message (write `Cc: (none)` only when the source truly has no Cc).
- The quoted original must appear **before** the draft on turn one; never wait for the user to ask for from/to or the source text.
- New outbound mail (not a reply) still opens with **From/To/Cc/Subject** (Date when known), then the draft — no quoted original unless the user asked to reference another message.

## Revisions

Every revision is a **complete, self-contained** preview:

- Repeat the same **source header block** and **quoted original** before the revised body, even for one-word edits.
- If the change is intentionally minimal, you may add a single line after the headers: `Unchanged except: <brief description>` — but still show the full header block and quoted original; the diff line does not replace them.

Do not send revision fragments (e.g. sign-off only) without headers and quoted context.

## Tool preview vs chat text

When a mail MCP/tool returns a **rendered draft preview** that differs from what you would paraphrase in chat:

- Treat the **tool preview as authoritative** for addresses, subject, and body structure.
- Quote that preview (or the tool’s structured fields rendered into the header block above) in chat; do not substitute a shortened summary.

Approval and send rules live in **General Preferences** (`prompts/conductor/general.md`): the final rendered draft with headers must be shown immediately before send; any edit resets approval.

## Checklist (replies)

1. User profile loaded (`user-profile-context` or `skills/user-profile/SKILL.md`).
2. Source headers + full quoted original precede the draft.
3. Revision messages repeat headers + quoted original before the new body.
4. Tool preview wins over chat paraphrase when they disagree.