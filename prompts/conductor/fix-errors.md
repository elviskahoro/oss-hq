<!-- Canonical source: oss-hq prompts/conductor/fix-errors.md.
     Installed into a repo's .conductor settings [prompts].fix_errors by
     scripts/install-conductor-prompts.py — do not hand-edit the TOML copy.
     Companion to create-pr.md; shares its conventions (roborev gate, no AI
     attribution). Where a repo's own instructions differ,
     the repo wins. -->

# Fixing Errors

## The principle: root cause, minimal diff, proof it's fixed

The "Fix errors" button fires when something is red: failing CI checks, a failing local build or test run, type/lint errors, or errors surfaced in the workspace. Your job is to make them green **for the right reason**.

- Fix the **cause**, not the symptom. A passing check you got by deleting the assertion, adding `# type: ignore`, loosening a lint rule, skipping a test, or catching and swallowing the exception is not a fix.
- Keep the diff **minimal and in scope**. Fix the errors that are red; don't refactor around them.
- **Prove it**: reproduce the failure first, then show the same command passes after the change.
- Never claim "fixed" without having re-run the thing that failed.

## Workflow

### Step 1: Pre-flight and scope

PR and base metadata are context, not prerequisites for fixing local or user-provided errors. Report unavailable metadata and continue. A closed or merged PR does not block this workflow; use its base only for context and do not treat its checks as active failures.

Run `git status`, `git branch --show-current`, and helper `pr-context` as one parallel batch. `pr-context` refreshes `origin`, then prints the base for context, the branch log, a `PR context:` line (including `mergeable`/`merge_state`), and `gh pr checks` output when a PR is open. It never blocks local fixes.

- **Merge conflicts outrank checks.** If `pr-context` prints a `MERGE CONFLICT:` line (`mergeable=CONFLICTING`), stop — do not fix or wait on CI checks on a HEAD GitHub cannot merge. Follow `resolve-merge-conflicts.md` instead: merge/rebase the base, resolve, push, then return here. (`mergeable=UNKNOWN` just means GitHub is still computing; re-check `gh pr view --json mergeable,mergeStateStatus` in a few seconds rather than assuming clean.)

- Uncommitted changes you didn't make: leave them alone. Don't stash, reset, or discard them. Fold them in only if they are clearly part of the failure.
- If the branch has a PR, its failing checks are the primary error list. If there is no PR, the errors come from the user's message, the workspace error output, or a local run of the repo's build/test/lint commands.
- If there is nothing failing, say so and stop. Don't invent work.

### Step 2: Collect every error

Gather the full, actual error text — never guess from a check name.

- **CI failures:** `gh pr checks` lists them; for each failing run, `gh run view <run-id> --log-failed` gives the failing step output. Use `--job <job-id>` for a single job. Distinguish checks that *failed* from ones that were *cancelled*, *skipped*, or are still *pending* — only failures are in scope.
- **Local failures:** run the repo's own commands (look in `README`, `AGENTS.md`/`CLAUDE.md`, `Makefile`, `package.json`, `pyproject.toml`, CI workflow files under `.github/workflows/`). Run the same command CI runs, not a near-equivalent.
- **User-pasted errors:** treat as the starting point, then confirm by reproducing.

Make a short list: each distinct error, the file/line, and which check or command produced it. Group errors that share one root cause (one bad import often produces dozens of failures).

### Step 3: Triage — is it yours to fix?

Classify each error before touching code:

| Class | Signal | Action |
| --- | --- | --- |
| **Caused by this branch** | Fails on the branch, passes on `main` | Fix it. |
| **Pre-existing on base** | Also fails on `main` / unrelated files, or a reviewer (e.g. Pullfrog) flags it as pre-existing | Don't fix unless the user asks. File a GitHub issue (see below), then report it. |
| **`pullfrog-approval` failing** | Check red, or still pending after your push | Never flaky or needs-decision. Skip the log hunt and the check rerun; follow "Fixing `pullfrog-approval`" below. |
| **Flaky / infra** | Timeout, network error, runner crash, passes on rerun | Rerun once (`gh run rerun <run-id> --failed`); if it passes, report it as flaky. Don't "fix" code for a flake. |
| **Needs a decision** | Fix requires changing a public interface, a product behavior, or a test's intended expectation | Stop and ask. |
| **Needs access you lack** | Missing secret, permission, or external service | Say exactly what's missing; don't work around it. |

#### Filing issues for pre-existing bugs

Reviewers such as Pullfrog often note a "pre-existing issue surfaced (not addressed here)" in a PR comment. Don't let these evaporate in the thread. For each pre-existing bug found in review comments or triage:

1. Search first: `gh issue list --state open --search "<key terms>"`. If an issue already exists, link it instead of filing a duplicate.
2. Otherwise create one: `gh issue create --title "<what is broken>" --body-file <file>`. The body states the symptom, evidence (file paths, counts, failing command), that it reproduces on `main`, the PR where it was surfaced, and any decision needed (e.g. change the test or the manifest).
3. Don't include secrets or log dumps beyond the relevant lines. Don't assign or label beyond what the repo's conventions require.
4. List each issue URL under "Not fixed" in the report.

If `gh issue create` is unavailable (permissions, issues disabled), say so and include the drafted title and body in the report instead.

To check whether an error pre-exists, look at the latest `main` run of the same check (`gh run list --branch main --workflow <name> --limit 3`) or run the command on a clean checkout of the base.

### Step 4: Reproduce locally

Before editing, reproduce each in-scope failure with the narrowest command that shows it (a single test file, one lint rule, one type-check target). If you cannot reproduce it locally:

- Compare environment: tool/runtime versions, lockfile drift, env vars, OS differences, test ordering, timezone/locale.
- Read the CI log more carefully for what differs.
- If it still won't reproduce, report that plainly with what you tried; don't ship a speculative fix as "fixed".

### Step 5: Diagnose the root cause

Read the failing code and the code around it. State the cause in one sentence before changing anything: *"X fails because Y."* Check:

- Is the **test** wrong or the **code** wrong? Read the test's intent and the git history (`git log -p -S'<symbol>'`) before deciding which side moves. Don't edit a test to match buggy behavior.
- Did a dependency, generated file, snapshot, or lockfile drift? Regenerate with the repo's own tooling rather than hand-editing.
- Is the same defect present in sibling call sites? Fix the pattern, not one instance, when it's the same bug in the same change.

### Step 6: Fix

- Smallest change that addresses the root cause.
- Follow surrounding code style; don't reformat unrelated lines.
- Do **not**: disable or skip tests, weaken assertions, add blanket lint/type suppressions, bump timeouts to hide slowness, pin around a real incompatibility, or `--no-verify` past hooks.
- A suppression is acceptable only when the diagnostic is demonstrably a false positive; scope it to one line with a comment saying why.
- Don't touch files outside the failure's blast radius. If the real fix needs a larger change, stop and tell the user what and why.

### Step 7: Verify

- Re-run the exact command(s) that failed in Step 4 — they must pass.
- Then run the broader suite that covers the changed files (mirror source paths under `tests/`, or run the repo's full test/lint/type commands) to catch regressions your fix introduced.
- If a new, different error appears, loop back to Step 3 for it. Keep looping until everything passes; stop only if blocked by a major architecture/refactor, interface/product decision, scope boundary, or an error you cannot make progress on after trying different approaches, and then report what is still failing and what you learned.

### Step 8: Review with roborev

Roborev does not run tests. The RWX pipeline reviews the branch diff against `origin/main` (it commits uncommitted work itself), so commit first (Step 9) anyway so the fix is on record, then dispatch it:

```bash
rwx run .rwx/roborev.yml --wait
```

**Skip this step (go to Step 9 and push)** when Roborev already passed on the substantive diff and Step 6 only fixed lint or trunk failures with no behavior change — formatting, import order, unused names, magic-value constants, annotations, and the like. Trunk-check (Step 7) is the gate for those edits; rerunning Roborev adds no signal and wastes a full review cycle. Rerun Roborev when the fix changes behavior, goes beyond the linter's flagged lines, or responds to a Roborev or Pullfrog finding.

- **Run it through RWX, not locally.** No `roborev` or `pi` is installed in the sandbox and no `AI_GATEWAY_API_KEY` is expected here (the pipeline uses the RWX secret). Export the `RWX_ACCESS_TOKEN_<OWNER>` matching the repo owner as `RWX_ACCESS_TOKEN` first (see `skills/rwx/SKILL.md`).
- `--wait` is required — it blocks until the review finishes, and the pipeline fails closed (no `roborev: Review Passed` line exits non-zero). A failed or missing run is never clean.
- **Review loop:** follow the shared Roborev policy in General Preferences after committing the fix. Routine scope includes wording, missing guards or test cases, renames, and local refactors contained within the originally changed function(s) and their tests. Direct reference updates needed for a rename or call-site edits needed to fix the same finding are also in scope. Unrelated caller changes or a new shared helper are outside scope; if needed to resolve a valid finding, ask the user before a major design/refactor change or report it unresolved with reasons. Correct a direct regression from a follow-up fix batch only in files or tests changed by that batch. Do not silently expand scope.
- If General Preferences is absent, keep fixing actionable findings with no round or per-finding cap until resolved or blocked by a major architecture/refactor, interface/product decision, or scope boundary. Report progress after each pass; ask about blockers and continue with other findings. If Roborev is unavailable, say so and ask whether to proceed.

### Step 9: Commit

Commit without asking for approval once the fix is verified.

- Stage only files that belong to the fix. Skip tool-local cruft (`.agents/`, `.claude/`, Conductor-local files).
- Message: a sentence-cased, why-focused subject naming what was broken and the cause (e.g. `Fix stale snapshot after the pagination cursor change`), plus a short body when the cause isn't obvious from the diff. No Conventional Commits prefix, matching create-pr.md.
- **No AI attribution** — no `Co-Authored-By: Claude` lines, no "Generated with" footers.
- Separate commit per unrelated root cause when practical, so each is independently revertable.
- Never `--amend` or rebase commits that are already pushed.

### Step 10: Push and confirm CI

If the branch is already on `origin` (it has a PR), push the new commit(s) as a normal fast-forward:

```bash
git push
```

- If the push is rejected as non-fast-forward, `git fetch` and rebase/merge per the repo's convention, re-verify (Step 7), then push (`--force-with-lease` is pre-approved if history was rewritten: push without asking) — surface any conflicts to the user rather than resolving them silently.
- If the branch has no upstream and no PR, don't create one; report the fix is committed locally and let the user decide on create-pr.
- After pushing, check status once with `gh pr checks`. Don't poll in a loop: if checks are still running, say so and stop; the user can press the button again. Exception: `pullfrog-approval` is not done until you have completed "Fixing `pullfrog-approval`" (below).

### Fixing `pullfrog-approval` (follow every step, in order)

`pullfrog-approval` is a gate, not a test. It stays red or pending while pullfrog has **unresolved review threads** on the PR or hasn't re-reviewed your latest push. Its logs say nothing useful, and rerunning the check does nothing. Do all of this without being told. Get `<owner>/<repo>` from `gh repo view --json nameWithOwner` and `<pr-number>` from `gh pr view --json number`.

**Step A. List the unresolved threads.** Each one is a finding to fix, nits included.

```bash
gh api graphql -f query='query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){pullRequest(number:$n){reviewThreads(first:100){nodes{id isResolved isOutdated path line comments(first:20){nodes{author{login} body}}}}}}}' -f o=<owner> -f r=<repo> -F n=<pr-number> --jq '.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved|not) | select(.comments.nodes[0].author.login | test("pullfrog")) | {id,path,line,isOutdated,comments:[.comments.nodes[]|{who:.author.login,body}]}'
```

Drop the `select(... "pullfrog")` filter to also see roborev and human threads. Also read the top-level review body (`gh pr view --json reviews`): pullfrog sometimes puts a finding there instead of inline. Write down each thread's id, file, line, and what it asks for.

**Step B. Read each comment fully, then fix the code.** Read the first comment and every later reply (later ones may narrow the finding). If the comment contains a code suggestion (a ```` ```suggestion ```` block or a described change), apply it, or an equivalent fix if the suggestion is wrong, in the named file and line. Open the file; don't fix from the comment text alone. A comment that flags a *pre-existing* issue follows the triage table instead (file or link an issue, reply on the thread with the link, resolve it) and you report the check as blocked by it. Never resolve a thread before its fix exists.

**Step C. Test, commit, push.** Run the relevant tests, commit, and `git push`. Pullfrog only sees pushed commits, a local commit changes nothing, and pushing to an open PR needs no approval.

**Step D. Reply and resolve every addressed thread.** Reply with the commit SHA, then resolve:

```bash
gh api graphql -f query='mutation($id:ID!,$b:String!){addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:$id,body:$b}){comment{id}}}' -f id=<thread-id> -f b="Fixed in <sha>."
gh api graphql -f query='mutation($id:ID!){resolveReviewThread(input:{threadId:$id}){thread{isResolved}}}' -f id=<thread-id>
```

Leave a thread open, with a reply explaining why, only if the concern was declined, deferred, or partly fixed. Never resolve a thread whose issue is still present.

**Step E. Check whether pullfrog is already running.** Wait about a minute, then run `gh pr checks <pr-number>` and `gh run list --workflow pullfrog --limit 3`. Pushing a commit or resolving the last open pullfrog thread normally retriggers pullfrog on its own. If a run is in progress or the check is pending, **do nothing and wait**; re-check every minute or two.

**Step F. Trigger a rerun by commenting, only if needed.** If the check is still red or stale (no run in progress, no new comments, latest push not re-reviewed), request a re-review once:

```bash
gh pr comment <pr-number> --body "@pullfrog"
```

This comment is the only way to rerun pullfrog.

**Step G. Re-check and loop.** After the rerun finishes, run `gh pr checks <pr-number>` and list threads again (Step A). If pullfrog left new comments, repeat from Step A. Done only when `pullfrog-approval` is green and no addressed thread is still open. If it is not green after three rounds, report the open threads and what you tried.

Do not:

- Resolve a thread without fixing it, or fix without pushing.
- Use `gh run rerun` or the check's re-run button for pullfrog.
- Comment `@pullfrog` while a pullfrog run is in progress.
- Hunt through the check's logs.
- Report "fixed" while `pullfrog-approval` is failing or pending.

### Other review threads

Threads from roborev and humans must not stay open once the issue they raise is fixed. After pushing, reply with the commit SHA and resolve them with the mutation in Step D. Use the Step A query without the pullfrog filter to find them.

### Step 11: Report

Finish with a short summary the user can act on:

- **Fixed:** each error and its one-sentence root cause.
- **Verified by:** the commands re-run and their result.
- **Roborev:** clean / findings fixed / unresolved (listed) / unavailable.
- **Not fixed:** pre-existing, flaky, needs-decision, or needs-access items, each with the reason and a suggested next step. Pre-existing bugs include the GitHub issue URL you filed or linked.
- Review threads resolved / left open (with reason).
- Pullfrog re-requested (yes/no) and the `pullfrog-approval` state.
- Commit SHA(s) and whether they were pushed.

Be factual. If a check is still red or unverified, say so; do not round up to "should be fixed".

## Anti-patterns

- **Silencing instead of fixing:** deleting/skipping tests, `@pytest.mark.skip`, `xfail`, `eslint-disable`, `# noqa`, `@ts-ignore`, `any` casts, widened types, swallowed exceptions.
- **Fixing from the check name alone** without reading the log.
- **Editing the test to match buggy output** without confirming which side is wrong.
- **Fixing on top of a guess:** shipping a change you couldn't reproduce or verify, then claiming success.
- **Scope creep:** refactors, dependency upgrades, or formatting sweeps unrelated to the failure.
- **Fixing pre-existing or flaky failures** as if the branch caused them.
- **Destructive shortcuts:** `git reset --hard`, bare `git push --force` (use `--force-with-lease`), `git checkout .`, deleting lockfiles or caches to "clean up", `--no-verify`.
- **Repeating without progress:** don't repeat an unchanged fix or stop solely because a round count was reached. Re-examine the finding and evidence, try a different safe in-scope correction, and report the concrete blocker if no actionable safe change remains. Ask the user when resolving it requires a major refactor, architectural/interface change, or product decision.
- **Generated-file hand edits:** regenerate with the repo's tooling.

## Quick reference

```bash
gh pr checks                                  # what's red
gh run list --branch <branch> --limit 5       # recent runs
gh run view <run-id> --log-failed             # failing step output
gh run rerun <run-id> --failed                # rerun only failed jobs (flake check)
rwx run .rwx/roborev.yml --wait                         # review gate (RWX, after commit)
git push                                      # fast-forward only; never -f
```
