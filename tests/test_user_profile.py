from __future__ import annotations

import importlib.util
from pathlib import Path

import pytest

_ROOT = Path(__file__).resolve().parents[1]
_SPEC = importlib.util.spec_from_file_location("user_profile", _ROOT / "ci" / "user_profile.py")
assert _SPEC is not None and _SPEC.loader is not None
up = importlib.util.module_from_spec(_SPEC)
import sys

sys.modules[_SPEC.name] = up
_SPEC.loader.exec_module(up)

SEED = _ROOT / "seeds" / "user-profile-learned.toml"


def test_is_durable_preference():
    assert up.is_durable_preference("Always hyperlink links in my emails")
    assert up.is_durable_preference("My signature should include pronouns")
    assert up.is_durable_preference("Use elvis@elvis.ai as my from address")
    assert not up.is_durable_preference("For this reply only, keep it short")


def test_resolve_from_address_uses_profile_default():
    profile = up.UserProfile(default_from_address="me@example.com")
    assert up.resolve_from_address(profile) == "me@example.com"


def test_resolve_from_address_explicit_wins():
    profile = up.UserProfile(default_from_address="me@example.com")
    assert up.resolve_from_address(profile, explicit="other@example.com") == "other@example.com"


def test_resolve_from_address_ambiguous_without_default():
    with pytest.raises(up.AmbiguousFromAddressError):
        up.resolve_from_address(None, available_identities=["a@x.com", "b@x.com"])


def test_merge_seed_and_render(tmp_path: Path):
    target = tmp_path / "user-profile.toml"
    overlay = up.profile_from_mapping(dict(up.seed_document_from_path(SEED)))
    up.save_profile(overlay, target)
    loaded = up.load_profile(target)
    assert loaded is not None
    context = up.render_session_context(loaded)
    assert "you@example.com" in context
    assert "Markdown hyperlinks" in context
    assert "Best," in context


def test_mail_draft_eval_uses_saved_rules_without_reteaching(tmp_path: Path):
    """Fresh session: checklist + context carry signature, sender, and link rules."""
    path = tmp_path / "profile.toml"
    up.save_profile(up.profile_from_mapping(dict(up.seed_document_from_path(SEED))), path)
    profile = up.load_profile(path)
    assert profile is not None
    checklist = up.mail_draft_checklist(profile)
    assert any("email-drafting/SKILL.md" in item for item in checklist)
    assert any("From to you@example.com" in item for item in checklist)
    assert any("hyperlinks" in item.lower() for item in checklist)
    assert any("signature" in item.lower() for item in checklist)
    rendered = up.render_session_context(profile)
    assert "user-profile/SKILL.md" in rendered
    assert "email-drafting/SKILL.md" in rendered