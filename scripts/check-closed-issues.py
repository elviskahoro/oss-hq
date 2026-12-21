#!/usr/bin/env python3
"""Report GitHub issues/PRs in a JSON watchlist that closed within a window.

Usage: check-closed-issues.py WATCHLIST.json SINCE_ISO8601 [--self-test]
Watched items are the union of:
  1. the watchlist file;
  2. every issue we authored in a repo we do not own, once closed after SINCE;
  3. every "Upstream: <issue or PR URL>" line in an open issue of ours labeled
     status::blocked-external.
When SLACK_BOT_TOKEN and SLACK_CHANNEL are set, closed items (with links) and lookup errors are
posted to Slack, and the exit code is 1 only if the post itself fails (lookup
errors and deleted items are reported in Slack, not as a failed run). Without it, exits 1 when any item closed or a lookup failed (so RWX's
run-result notification fires); exits 0 otherwise.  GITHUB_TOKEN is optional,
but without it private repos are invisible and the rate limit is low.
"""
import json
import os
import re
import sys
import urllib.parse
import urllib.error
import urllib.request
from datetime import datetime


def parse(ts):
    return datetime.fromisoformat(ts.replace("Z", "+00:00"))


AUTHOR = "elviskahoro"
OWNERS = ("elviskahoro", "Marchili")
BLOCKED_LABEL = "status::blocked-external"
UPSTREAM = re.compile(
    r"^Upstream:\s*https://github\.com/([\w.-]+/[\w.-]+)/(?:issues|pull)/(\d+)",
    re.MULTILINE,
)


def get(path, _retry_unauthenticated=True):
    headers = {"Accept": "application/vnd.github+json"}
    token = os.environ.get("GITHUB_TOKEN")
    if token and _retry_unauthenticated:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(f"https://api.github.com/{path}", headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        if e.code == 404:
            raise  # callers distinguish a missing issue
        detail = e.read().decode("utf-8", "replace")[:300]
        # Some orgs (e.g. warpdotdev) forbid classic PATs outright; a local
        # run with GITHUB_TOKEN=<pat> then errors on every one of their
        # issues. Retry once without auth (public repos only need that).
        # CI uses a GitHub App token, which those orgs accept, so this
        # never triggers there.
        if (
            _retry_unauthenticated
            and token
            and e.code == 403
            and "forbids access via a personal access token" in detail
        ):
            return get(path, _retry_unauthenticated=False)
        e.msg = f"{e.msg}: {detail}"
        raise


def fetch(repo, number):
    return get(f"repos/{repo}/issues/{number}")


def slack_text(hits, errors, gone=()):
    lines = []
    if gone:
        lines.append(f"*{len(gone)} watched item(s) deleted or moved (remove from watched-issues.json)*")
        lines += [f"• {g}" for g in gone]
    if hits:
        lines.append(f"*{len(hits)} watched item(s) closed*")
        lines += [f"• {h}" for h in hits]
    if errors:
        lines.append(f"*{len(errors)} lookup error(s)*")
        lines += [f"• {e}" for e in errors]
    return "\n".join(lines)


def already_posted(token, channel, text, window_s=3600):
    """True if the bot already posted identical text recently (duplicate cron runs)."""
    import time
    q = urllib.parse.urlencode({"channel": channel, "oldest": time.time() - window_s, "limit": 50})
    req = urllib.request.Request(
        f"https://slack.com/api/conversations.history?{q}",
        headers={"Authorization": f"Bearer {token}"},
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            res = json.load(r)
    except Exception:
        return False
    if not res.get("ok"):  # e.g. missing_scope: fall back to posting
        return False
    return any(m.get("text") == text for m in res.get("messages", []))


def post_slack(token, channel, text):
    body = json.dumps({"channel": channel, "text": text}).encode()
    req = urllib.request.Request(
        "https://slack.com/api/chat.postMessage",
        body,
        {"Content-Type": "application/json; charset=utf-8", "Authorization": f"Bearer {token}"},
    )
    with urllib.request.urlopen(req, timeout=30) as r:
        res = json.load(r)
    if not res.get("ok"):
        raise RuntimeError(res.get("error", "unknown"))


def search(query):
    items, page = [], 1
    while True:
        q = urllib.parse.urlencode({"q": query, "per_page": 100, "page": page})
        data = get(f"search/issues?{q}")
        items += data["items"]
        if len(data["items"]) < 100:
            return items
        page += 1


def authored_query(since):
    excluded = " ".join(f"-user:{o}" for o in OWNERS)
    return f"author:{AUTHOR} is:issue closed:>{since:%Y-%m-%dT%H:%M:%SZ} {excluded}"


def repo_of(item):
    return item["repository_url"].split("/repos/", 1)[1]


def upstream_refs(issues):
    """Watch entries for the Upstream: lines of our blocked issues."""
    return [
        {
            "repo": repo,
            "number": int(number),
            "why": f"blocks {repo_of(i)}#{i['number']}",
        }
        for i in issues
        for repo, number in UPSTREAM.findall(i.get("body") or "")
    ]


def merge(*lists):
    """Combine watch entries, one per issue, keeping every reason."""
    merged = {}
    for it in (it for items in lists for it in items):
        entry = merged.setdefault(
            (it["repo"].lower(), it["number"]),
            {"repo": it["repo"], "number": it["number"], "why": ""},
        )
        if it.get("why"):
            entry["why"] = "; ".join(filter(None, [entry["why"], it["why"]]))
    return list(merged.values())


def newly_closed(data, since):
    if data.get("state") == "closed" and data.get("closed_at"):
        return parse(data["closed_at"]) > since
    return False


def main(argv):
    if "--self-test" in argv:
        s = parse("2026-01-02T00:00:00Z")
        assert newly_closed({"state": "closed", "closed_at": "2026-01-02T01:00:00Z"}, s)
        assert not newly_closed({"state": "closed", "closed_at": "2026-01-01T01:00:00Z"}, s)
        assert not newly_closed({"state": "open"}, s)
        blocked = {
            "repository_url": "https://api.github.com/repos/me/fork",
            "number": 1,
            "body": "Upstream: https://github.com/up/stream/issues/7 (up/stream)",
        }
        refs = upstream_refs([blocked])
        assert refs == [{"repo": "up/stream", "number": 7, "why": "blocks me/fork#1"}]
        assert len(merge([{"repo": "up/stream", "number": 7}], refs)) == 1
        # A repo forbidding classic PATs (warpdotdev) must be retried once
        # without auth instead of erroring every local lookup.
        import io

        calls = []

        def fake_urlopen(req, timeout=30):
            calls.append(req.get_header("Authorization"))
            if calls[-1]:
                body = b'{"message":"`x` forbids access via a personal access token (classic)."}'
                raise urllib.error.HTTPError(req.full_url, 403, "Forbidden", {}, io.BytesIO(body))
            return io.BytesIO(b'{"state":"open"}')

        real_urlopen, real_token = urllib.request.urlopen, os.environ.get("GITHUB_TOKEN")
        urllib.request.urlopen, os.environ["GITHUB_TOKEN"] = fake_urlopen, "pat"
        try:
            assert get("repos/warpdotdev/warp/issues/1") == {"state": "open"}
            assert calls[0] and calls[1] is None
            # A non-PAT 403 must still raise, not retry.
            def rate_limited(req, timeout=30):
                raise urllib.error.HTTPError(
                    req.full_url, 403, "Forbidden", {}, io.BytesIO(b'{"message":"rate limit"}')
                )

            urllib.request.urlopen = rate_limited
            try:
                get("repos/warpdotdev/warp/issues/1")
                raise AssertionError("expected HTTPError")
            except urllib.error.HTTPError:
                pass
        finally:
            urllib.request.urlopen = real_urlopen
            if real_token is None:
                os.environ.pop("GITHUB_TOKEN", None)
            else:
                os.environ["GITHUB_TOKEN"] = real_token
        print("self-test ok")
        return 0
    items = json.load(open(argv[1]))["items"]
    since = parse(argv[2])
    hits, errors, gone = [], [], []
    authored, blocked = [], []
    try:
        authored = [
            {"repo": repo_of(i), "number": i["number"], "why": "we filed it"}
            for i in search(authored_query(since))
        ]
    except Exception as e:
        errors.append(f"search for issues we filed: {e}")
    for owner in OWNERS:
        try:
            query = f'user:{owner} is:issue is:open label:"{BLOCKED_LABEL}"'
            blocked += upstream_refs(search(query))
        except Exception as e:
            errors.append(f"search for blocked issues in {owner}: {e}")
    for it in merge(items, blocked, authored):
        try:
            d = fetch(it["repo"], it["number"])
        except urllib.error.HTTPError as e:
            if e.code == 404:
                gone.append(f"{it['repo']}#{it['number']} returns 404 (deleted, moved or private); why watched: {it.get('why', '')}")
            else:
                errors.append(f"{it['repo']}#{it['number']}: {e}")
            continue
        except Exception as e:  # keep checking the rest
            errors.append(f"{it['repo']}#{it['number']}: {e}")
            continue
        kind = "PR" if "pull_request" in d else "issue"
        if newly_closed(d, since):
            why = f"\n  why watched: {it['why']}" if it.get("why") else ""
            hits.append(f"CLOSED {kind} {it['repo']}#{it['number']}: {d['title']} {d['html_url']}{why}")
        else:
            print(f"still {d['state']}: {it['repo']}#{it['number']}")
    for g in gone:
        print(f"GONE {g}")
    for e in errors:
        print(f"ERROR {e}")
    for h in hits:
        print(h)
    token, channel = os.environ.get("SLACK_BOT_TOKEN"), os.environ.get("SLACK_CHANNEL")
    if token and channel and (hits or errors or gone):
        try:
            text = slack_text(hits, errors, gone)
            if already_posted(token, channel, text):
                print("duplicate run: identical Slack message already posted, skipping")
            else:
                post_slack(token, channel, text)
        except Exception as e:
            print(f"ERROR slack post failed: {e}")
            return 1
        return 0
    return 1 if hits or errors else 0


sys.exit(main(sys.argv))
