"""Persistent user profile for durable agent preferences (signature, sender, links, formatting).

Canonical on-disk record: ~/.conductor/user-profile.toml (syncs from the user's Mac when
Conductor file sync is on). Loaded at session start and when drafting outbound mail.
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import tomlkit
from tomlkit import items

PROFILE_VERSION = 1
DEFAULT_PROFILE_PATH = Path.home() / ".conductor" / "user-profile.toml"

# Utterance cues for standing preferences vs one-off task instructions.
_DURABLE_CUES = re.compile(
    r"""
    (?:
      \balways\b |
      \bnever\b |
      \bfrom\s+now\s+on\b |
      \bevery\s+(?:email|message|time)\b |
      \bmy\s+(?:signature|address|from(?:\s+address)?)\b |
      \buse\s+[\w.@+-]+\s+as\s+(?:my\s+)?(?:from|sender)\b |
      \bpronouns?\s+(?:are|is)\b
    )
    """,
    re.IGNORECASE | re.VERBOSE,
)


@dataclass
class ProfileLink:
    label: str
    url: str


@dataclass
class UserProfile:
    version: int = PROFILE_VERSION
    default_from_address: str = ""
    pronouns_line: str = ""
    signature_block: str = ""
    profile_links: list[ProfileLink] = field(default_factory=list)
    formatting_invariants: list[str] = field(default_factory=list)

    def validate(self) -> None:
        if self.version != PROFILE_VERSION:
            raise ValueError(f"unsupported profile version {self.version}")
        if self.default_from_address and "@" not in self.default_from_address:
            raise ValueError("default_from_address must look like an email address")


class AmbiguousFromAddressError(ValueError):
    """More than one plausible from-address and no profile default."""


def default_profile_path() -> Path:
    override = __import__("os").environ.get("CONDUCTOR_USER_PROFILE")
    if override:
        return Path(override).expanduser()
    return DEFAULT_PROFILE_PATH


def _parse_links(raw: Any) -> list[ProfileLink]:
    if not isinstance(raw, list):
        return []
    links: list[ProfileLink] = []
    for entry in raw:
        if not isinstance(entry, dict):
            continue
        label = str(entry.get("label", "")).strip()
        url = str(entry.get("url", "")).strip()
        if label and url:
            links.append(ProfileLink(label=label, url=url))
    return links


def _parse_invariants(raw: Any) -> list[str]:
    if not isinstance(raw, list):
        return []
    out: list[str] = []
    for entry in raw:
        if isinstance(entry, dict) and "rule" in entry:
            text = str(entry["rule"]).strip()
        else:
            text = str(entry).strip()
        if text:
            out.append(text)
    return out


def profile_from_mapping(data: dict[str, Any]) -> UserProfile:
    profile = UserProfile(
        version=int(data.get("version", PROFILE_VERSION)),
        default_from_address=str(data.get("default_from_address", "")).strip(),
        pronouns_line=str(data.get("pronouns_line", "")).strip(),
        signature_block=str(data.get("signature_block", "")).strip(),
        profile_links=_parse_links(data.get("profile_links")),
        formatting_invariants=_parse_invariants(data.get("formatting_invariants")),
    )
    profile.validate()
    return profile


def load_profile(path: Path | None = None) -> UserProfile | None:
    path = path or default_profile_path()
    if not path.is_file():
        return None
    text = path.read_text(encoding="utf-8")
    data = tomlkit.parse(text)
    if not isinstance(data, dict):
        raise ValueError(f"{path}: expected a TOML table at the root")
    return profile_from_mapping(data)


def profile_to_document(profile: UserProfile) -> items.Table:
    doc = tomlkit.table()
    doc.add("version", profile.version)
    if profile.default_from_address:
        doc.add("default_from_address", profile.default_from_address)
    if profile.pronouns_line:
        doc.add("pronouns_line", profile.pronouns_line)
    if profile.signature_block:
        doc.add("signature_block", profile.signature_block)
    links = tomlkit.aot()
    for link in profile.profile_links:
        row = tomlkit.table()
        row.add("label", link.label)
        row.add("url", link.url)
        links.append(row)
    if profile.profile_links:
        doc.add("profile_links", links)
    inv = tomlkit.aot()
    for rule in profile.formatting_invariants:
        row = tomlkit.table()
        row.add("rule", rule)
        inv.append(row)
    if profile.formatting_invariants:
        doc.add("formatting_invariants", inv)
    return doc


def save_profile(profile: UserProfile, path: Path | None = None) -> Path:
    profile.validate()
    path = path or default_profile_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(tomlkit.dumps(profile_to_document(profile)), encoding="utf-8")
    return path


def merge_profiles(base: UserProfile, overlay: UserProfile) -> UserProfile:
    merged = UserProfile(
        version=PROFILE_VERSION,
        default_from_address=overlay.default_from_address or base.default_from_address,
        pronouns_line=overlay.pronouns_line or base.pronouns_line,
        signature_block=overlay.signature_block or base.signature_block,
        profile_links=overlay.profile_links or base.profile_links,
        formatting_invariants=_dedupe_strings(
            base.formatting_invariants + overlay.formatting_invariants
        ),
    )
    merged.validate()
    return merged


def _dedupe_strings(items_list: list[str]) -> list[str]:
    seen: set[str] = set()
    out: list[str] = []
    for item in items_list:
        key = item.casefold()
        if key in seen:
            continue
        seen.add(key)
        out.append(item)
    return out


def is_durable_preference(utterance: str) -> bool:
    """True when the user is stating a standing preference, not a one-off instruction."""
    return bool(_DURABLE_CUES.search(utterance))


def resolve_from_address(
    profile: UserProfile | None,
    *,
    explicit: str | None = None,
    available_identities: list[str] | None = None,
) -> str:
    """Pick the from-address before drafting. Never guess from a name fragment at send time."""
    if explicit and explicit.strip():
        return explicit.strip()
    if profile and profile.default_from_address:
        return profile.default_from_address
    identities = [i.strip() for i in (available_identities or []) if i.strip()]
    if len(identities) == 1:
        return identities[0]
    if len(identities) > 1:
        raise AmbiguousFromAddressError(
            "multiple from-address identities available; ask the user once before drafting"
        )
    raise AmbiguousFromAddressError("no from-address configured; ask the user once before drafting")


def render_session_context(profile: UserProfile) -> str:
    """Markdown block agents should treat as loaded profile state."""
    lines = ["## User profile (durable preferences)", ""]
    if profile.default_from_address:
        lines.append(f"- **Default from-address:** `{profile.default_from_address}`")
    if profile.pronouns_line:
        lines.append(f"- **Pronouns:** {profile.pronouns_line}")
    if profile.profile_links:
        lines.append("- **Profile links:**")
        for link in profile.profile_links:
            lines.append(f"  - {link.label}: {link.url}")
    if profile.formatting_invariants:
        lines.append("- **Formatting invariants:**")
        for rule in profile.formatting_invariants:
            lines.append(f"  - {rule}")
    if profile.signature_block:
        lines.extend(["", "**Signature block (append verbatim unless the user overrides):**", "```", profile.signature_block.rstrip(), "```"])
    lines.append("")
    lines.append(
        "When the user states a new durable preference (always/never/my signature/my address), "
        "update `~/.conductor/user-profile.toml` in the same turn without being asked. "
        "Confirm in one line. See `skills/user-profile/SKILL.md`."
    )
    lines.append(
        "For reply layout (headers, quoted original, revisions), see `skills/email-drafting/SKILL.md`."
    )
    return "\n".join(lines)


def mail_draft_checklist(profile: UserProfile) -> list[str]:
    """Ordered reminders for outbound mail drafting (used by eval and agents)."""
    checklist: list[str] = [
        "Open replies with From/To/Cc/Date/Subject, full quoted original, then the draft "
        "(repeat headers on every revision; see skills/email-drafting/SKILL.md).",
    ]
    if profile.default_from_address:
        checklist.append(f"Set From to {profile.default_from_address} before drafting.")
    for rule in profile.formatting_invariants:
        checklist.append(rule)
    if profile.signature_block:
        checklist.append("End with the saved signature block (blank line before sign-off).")
    if profile.profile_links:
        checklist.append("Use saved profile links where relevant (hyperlinked names).")
    return checklist


def seed_document_from_path(seed_path: Path) -> items.Table:
    data = tomlkit.parse(seed_path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError(f"{seed_path}: expected a TOML table at the root")
    profile_from_mapping(data)  # validate
    return data


def cmd_context(_: argparse.Namespace) -> int:
    profile = load_profile()
    if profile is None:
        print("No user profile at", default_profile_path())
        return 0
    print(render_session_context(profile))
    return 0


def cmd_show(_: argparse.Namespace) -> int:
    profile = load_profile()
    if profile is None:
        print("{}", file=sys.stderr)
        return 1
    import json

    print(
        json.dumps(
            {
                "version": profile.version,
                "default_from_address": profile.default_from_address,
                "pronouns_line": profile.pronouns_line,
                "signature_block": profile.signature_block,
                "profile_links": [link.__dict__ for link in profile.profile_links],
                "formatting_invariants": profile.formatting_invariants,
            },
            indent=2,
        )
    )
    return 0


def cmd_seed(args: argparse.Namespace) -> int:
    seed_path = Path(args.seed_file)
    overlay = profile_from_mapping(dict(seed_document_from_path(seed_path)))
    existing = load_profile(args.profile) or UserProfile()
    merged = merge_profiles(existing, overlay)
    out = save_profile(merged, args.profile)
    print(f"Seeded profile written to {out}")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Conductor user profile helpers")
    sub = parser.add_subparsers(dest="command", required=True)

    p_ctx = sub.add_parser("context", help="Print markdown profile block for agent sessions")
    p_ctx.set_defaults(func=cmd_context)

    p_show = sub.add_parser("show", help="Print profile as JSON")
    p_show.set_defaults(func=cmd_show)

    p_seed = sub.add_parser("seed", help="Merge a seed TOML file into the profile")
    p_seed.add_argument("seed_file", type=Path)
    p_seed.add_argument("--profile", type=Path, default=None)
    p_seed.set_defaults(func=cmd_seed)

    args = parser.parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())