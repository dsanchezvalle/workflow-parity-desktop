---
name: start
description: Orchestrate the implementation of an approved issue end-to-end — branch, plan-review, implement, code-review, verify, push. Works in both desktop (gh CLI) and web/mobile (git + GitHub MCP) sessions via capability detection. Use when the user says "start #N", "let's implement #N", or when the analyze plan has been approved.
---

# start

The orchestrator. Runs other skills in sequence, never skips a step.

> **One skill, two surfaces.** The body below is the desktop path
> (authenticated `gh` CLI). In a web/mobile session without `gh`,
> version-control operations (branch, commit, rebase, push) still use
> `git`; every GitHub API read/write goes through the GitHub MCP server.
> Read the body for *what* each step does, then apply the **MCP /
> web-session overrides** appendix at the end for *how*.
>
> **Capability detection.** If an authenticated `gh` is available, follow
> the body as written. If not, and a GitHub MCP server is connected, follow
> the appendix. If neither is available, stop and say so.

## Preconditions

- The issue must have **either** a `status: ready` label **or** an
  `effort/E0`–`effort/E3` label applied. If both are absent the issue
  has not been triaged. Refuse and tell the human:

  > This issue has not been triaged. Run `/analyze #N` first to
  > classify effort and post a plan; then re-run `/start #N`.

  Rationale: skipping `/analyze` means there is no plan to review,
  which makes `code-review (plan)` operate on nothing and breaks the
  audit trail.
- The issue has an **approved plan** comment. The **only** valid approval
  signal is a **dedicated** maintainer comment on the issue whose point is
  the approval — `approved` (any case, `aprobado`, a courtesy word such as
  "approved, thanks" allowed) — a durable, auditable decision record
  visible to any future reader of the thread. A comment that merely
  contains the word (a quote, a question, a negation, a status line such
  as "Plan approved. Moving to In Progress.") never counts, and neither
  does a workflow record (`[decision]`, `[review response …]`, the state
  comment…): agent comments can carry the maintainer's identity. If no
  dedicated approval exists, stop and ask the human to post one. The
  exceptions are the opt-in overnight lane (*Overnight lane mode* below)
  and an E0/E1 piece of an approved split, whose plan the human approved
  with the split: `bash .github/scripts/epic.sh approval <issue>` prints
  `approved <proposal> <approval>` (anything else, `none: …`, means it
  needs its own `approved`).
- The issue is not an epic. An issue labelled `type/epic` is never started:
  refuse and point at its open sub-issues.
- **Delivery group.** `bash .github/scripts/epic.sh group <issue>` prints
  the issue and the members of its `[delivery group]`. With more than one
  line, this run delivers the whole group (*Delivery groups* below); every
  member must pass the approval and effort checks above. Started on a
  member that is not the primary (the first line of its primary's group),
  refuse and name the primary.
- An E1–E3 plan carries the completion contract (`Acceptance` / `Out of
  scope` / `Verify`; see `analyze`). An E2 or E3 plan without it is
  refused here — the adversarial review and the push gate judge against
  it. Ask for the plan to be completed and re-approved.
- The working tree is clean (`git status` empty).
- The default branch is `develop`. Pull latest before branching.
- The remote is reachable (`git fetch origin` succeeds). If it fails, stop
  and report the exact error — do not implement work the session cannot
  push.

If any precondition fails, **stop** and tell the human exactly which one.

## Steps

1. **Move issue to In Progress.** Apply `status: in progress` and remove
   `status: ready`. If a Project v2 board is configured, also invoke the
   sidecar to mirror the move onto it:

   ```bash
   OWNER=$(gh repo view --json owner -q .owner.login)
   # Project number: prefer the committed .github/project.env, fall back to
   # the legacy PROJECT_NUMBER repo variable (pre-v1.11 installs).
   NUMBER=$(grep -E '^PROJECT_NUMBER=' .github/project.env 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '[:space:]')
   NUMBER=${NUMBER:-$(gh variable get PROJECT_NUMBER 2>/dev/null || echo "")}
   if [ -n "$NUMBER" ]; then
     OWNER="$OWNER" NUMBER="$NUMBER" \
     REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" \
     ISSUE="<this-issue-number>" STATUS="In Progress" \
       bash .github/scripts/project-status-set.sh
   fi
   ```

   `project-status.yml` does **not** handle this transition — it runs on
   PR events, and at this point in the flow there is no PR yet. The
   workflow takes over for `In Review` (PR open) and `Done` (PR merged).
   Where `project-status-labeled.yml` is installed, applying the label also
   moves the board; the sidecar call stays as the desktop primary and the
   two are idempotent. Label names are exact — see `AGENTS.md` →
   `Required labels`. Then create the **state comment** (see *State
   comment* below).
2. **Branch** from `origin/develop`:
   - Type prefix from the issue's `type/*` label (or asked, if absent):
     one of `feat`, `fix`, `docs`, `refactor`, `chore`, `test`.
   - Slug: kebab-case of the issue title, max 6 words.
   - Branch name: `<type>/<issue>-<slug>`.
   - **Fail-fast push check**: run `git push --dry-run -u origin <branch>`
     now. A dry run contacts the remote without updating refs or triggering
     workflows. If it fails (auth, permissions), stop and report the exact
     error before any implementation work happens.
3. **Plan review** — invoke `code-review` in `plan` mode against the
   approved plan. If `REQUEST CHANGES`, post the review on the issue, stop.
4. **Implement** — delegated to the `implementer` subagent with the plan's
   `Exec` profile (*Implementation and escalation* below). Commits are
   logical, and each one:
   - is Conventional (`<type>(<scope>): <subject>`),
   - keeps the tree green (lint + typecheck pass),
   - is small enough to review on its own,
   - stays inside the plan's scope: anything the subagent reports outside
     it is posted as a `[follow-up]` comment on the issue, not committed
     (AGENTS.md → *Follow-up convention*).

   Before proposing scope the human could accept (*Scope added*), check
   AGENTS.md → *Macro triage*, signal D: an addition in another area, or one
   that would raise the effort level, is recommended as a split instead —
   `[follow-up] split: <what> — <why>` — while this issue keeps its
   approved plan. The human still decides.

   If the plan marks a decision with `(record)`, write its long-form record
   from [decision-record.md](decision-record.md) in this branch and link it
   from the decision's log line at delivery. Keep it true to what was finally
   built.
5. **Code review** — first run each `Verify` command from the plan (or
   perform its `manual:` check) and keep the observed result: it is the
   evidence `code-review` checks every `Acceptance` item against. Then invoke `code-review` in `code` mode. If
   `REQUEST CHANGES`, fix in new commits, run `Verify` again (evidence must
   come from the final code), and re-run the review. Do not amend reviewed
   commits. **Cap:** at most 2 `REQUEST CHANGES` verdicts; after the 2nd,
   apply *After the last round* (see *Adversarial review*) to the open
   findings instead of a 3rd review. Before applying any fix, run the
   *Stop check* in that section. If `code-review` stops because the
   toolchain is unavailable in this environment (web/mobile), resolve that
   first — do not push unreviewed code.
5b. **Adversarial review** — on an opted-in repo, for E2, E3 and boosted
   E1, run the bounded review loop in *Adversarial review* below. It ends
   in a closed loop with `Verify` passing on the head, in a hand-off to the
   PR (*Layers*: the reviewer could not run here), or in a stop for a
   stop category (`status: blocked`, no push). A missing or failing
   reviewer never blocks. Everything else skips it.
6. **Sync check** — if any of `CLAUDE.md`, `AGENTS.md`, or
   `.github/workflows/` changed, run `verify-sync`. If it fails, stop.
7. **Rebase** onto `origin/develop`. Resolve any conflicts in the PR
   description, not silently. If the rebase changed the SHA and step 5b
   ran, run `Verify` again on the new SHA and record it in the state
   comment (`verify pass @ <new sha>`) before pushing.
8. **Push** the branch — when step 5b ran, only through the **push gate**
   (see *Adversarial review*). The `auto-pr.yml` workflow opens the PR.
   When step 5b handed off to the PR, continue it there once the PR exists
   (*Layers* → layer 2).

## Implementation and escalation

Planning, reviews, GitHub and the push stay in this session. The code is
written by the `implementer` subagent (`.claude/agents/implementer.md`), on
the profile the approved plan names.

**Profile.** Read the plan's `Exec: <model>/<effort>` line. Models: `sonnet`,
`opus`, and `fable` only when `CLAUDE.md` says `premium-model: fable`.
Efforts: `low`, `medium`, `high`; `xhigh` / `max` only because the maintainer
wrote them. If the line is missing, repeated or invalid, names `fable` with
the switch off, or the plan was edited after its approval, use the default:
`sonnet/medium` for E0/E1, `sonnet/high` for E2/E3. Say which one you use
and why.

**Launch.** Call the subagent with `subagent_type: implementer`, `model` and
`effort` from the profile, and a prompt with the full plan, the accepted
`[decision]`s, the plan-review notes, the branch, and any long-form record
to write. It sees none of this conversation. When it returns, check the
commits against its report (`git log`, `git diff origin/develop...HEAD`)
before going on; its report is not evidence for `Verify`.

**Later fixes.** Accepted review findings and Verify or CI failures go to the
subagent too, with the finding or the failing output. Make a one-line fix
yourself when explaining it would take longer.

**Escalation.** When Verify or CI has failed twice on the current profile,
the next fix goes **one** step up, with the count back at zero:

`sonnet/medium` → `sonnet/high` → `opus/high`

A profile outside the ladder joins it at the next step above (`sonnet/low` →
`sonnet/medium`; `opus/low`, `opus/medium` → `opus/high`). Never go past
`opus/high`, and never escalate to `fable`. Two failures at `opus/high`, or
on a profile above it, are a stop: state comment with `phase: blocked`, the
failing output in `blockers`, and ask the human. Failures that are not the
code's (network, missing toolchain, a flaky job that passes on re-run) do
not count.

Keep the profile in the state comment's `last step`, with the failures on it:
`4 — Implement (sonnet/high, 1 failed)`. A later session continues from
there.

If the subagent cannot be launched, implement in this session and say so.
Never stop for that.

## Post-push

- **Confirm the PR was opened.** `auto-pr.yml` is the **sole** PR
  creator — do **not** run `gh pr create`. Poll `gh pr view <branch>`
  for up to 30s / 6 × 5s. If the PR is still absent after 30s, check
  whether an `auto-pr` workflow run is still pending:
  ```bash
  gh run list --workflow=auto-pr.yml --branch <branch> \
    --json status,conclusion \
    --jq '[.[] | select(.status == "in_progress" or .status == "queued")]'
  ```
  If a run is pending or just completed, wait up to another 30s. Only
  if polling times out **and** no `auto-pr` run is pending or succeeded,
  fall back to `gh pr create`. If the fallback returns a 422 / "A pull
  request already exists" error, treat it as success and re-fetch with
  `gh pr view <branch>`.
- Confirm `project-status.yml` moved the issue to In Review.
- **Adversarial review on the PR** — only when the state comment says
  `reviewer: pr: …`: run layer 2 (*Adversarial review* → *Layers*) now.
- **Fill the verification slot in the PR body.** `auto-pr.yml` opens
  the PR with a `## Verification` section containing the placeholder
  `<!-- start fills here -->`. Replace it with the 1–3 line
  verification summary required by the start contract:

  ```bash
  PR=<pr-number>
  SUMMARY="<1-3 lines: each Verify command or manual: check → observed result; build, tests>"
  CURRENT=$(gh pr view "$PR" --json body --jq .body)
  NEW=${CURRENT/<!-- start fills here -->/$SUMMARY}
  gh pr edit "$PR" --body "$NEW"
  ```

  If the placeholder is absent (e.g. consumer pinned an older
  `auto-pr.yml`), append a fresh `## Verification` section with the
  same summary text instead of editing the placeholder. When step 5b ended
  with no review (`reviewer: not run: …`), add the line
  `Adversarial review not run: <cause>.` to that summary.
- Watch CI; if a check fails, fix it before tagging a reviewer (twice on the
  same profile → *Implementation and escalation*).
- **Decision breadcrumbs.** If during the implementation you pivoted
  technically, dropped or added scope versus the approved plan, or
  acted on a `code-review` `REQUEST CHANGES` iteration, post a
  `[decision] <what changed> — <why>.` comment (added scope also carries
  `Acceptance:` / `Verify:` lines — AGENTS.md → *Scope added*) on every surface that exists
  when the decision is taken — always the issue, and the PR once `auto-pr`
  opens it (a pre-push decision goes on the issue and is mirrored to the PR
  when it opens; never demanded before) — per AGENTS.md →
  Decision-breadcrumb convention.
- **Decision log.** For each item under the plan's `Decisions to log` that
  **held** through implementation and review, and any lasting decision taken
  on the way, post one comment on the PR, with the final wording, all on one
  line:

  ```bash
  gh pr comment <PR> --body '[decision log] <area>: <what was decided> — <what was ruled out and why>.'
  ```

  Post it only now, never earlier: a choice reversed before delivery is not
  logged. Skip one the issue or PR already carries. It is a publication
  record for the changelog, not a `[decision]`: it neither amends the plan nor
  closes a finding (AGENTS.md → *Decision-breadcrumb convention*). Nothing to
  log is fine; never block on it.
- **Pre-merge freshness check.** The merge itself is the human's call and
  happens after `start` returns, but the freshness gate is part of this
  contract: **immediately before merging**, re-read the PR's current state —
  do not merge on the read you took at code-review time. An async reviewer (an
  external bot such as Codex, or a colleague) can land a comment *after*
  approval but *before* the merge; merging blind misses it.

  ```bash
  gh pr view <PR> --json reviews,comments,statusCheckRollup   # summaries + issue comments + checks
  gh api repos/<owner>/<repo>/pulls/<PR>/comments             # inline review-thread comments
  ```

  Both calls are needed: `gh pr view` does **not** return inline review
  comments (the line-anchored ones an async bot like Codex posts) — those come
  only from the `pulls/<PR>/comments` API, so reading just the first leaves the
  late feedback unseen. (MCP / web session: `get_pull_request_reviews` +
  `get_pull_request_comments` + `get_pull_request_status`.) If
  anything landed since the last review, judge it like any other review
  comment — never auto-apply, decline with a reason when a design decision
  forbids it — and address it in a new commit before merging, leaving a
  `[decision]` breadcrumb if it changes the trajectory. Reviewer-agnostic and
  cheap: two read calls. See AGENTS.md → Pre-merge freshness.

## Delivery groups

A group is up to 3 E0/E1 issues of one area that ship in one PR (AGENTS.md →
*Macro triage*). The primary drives the run; the members follow it:

- **Step 1** — every member goes to `status: in progress` (and the board,
  when configured). The state comment lives on the primary only; each other
  member gets `[grouped] delivered with #<primary>` once.
- **Step 2** — the branch is named after the primary.
- **Step 4** — the group runs on the highest `Exec` of its members: model
  first (`sonnet` < `opus` < `fable`), then effort.
- **Steps 3 and 5** — `code-review` judges the change against every
  member's plan; `Verify` runs every member's commands and the evidence is
  kept per member.
- **Commits** — one or more per member, so a member can be reverted on its
  own.
- **Step 8** — `auto-pr.yml` writes a `Closes` line per member;
  `project-status.yml` moves and closes exactly those members. Check after
  the push that every member shows `status: in review`.
- **Post-push** — the verification summary lists each member. A member
  dropped on the way is removed from the PR body (`Closes`), keeps its own
  issue and gets a `[decision]` saying why.

## Adversarial review (step 5b)

An independent reviewer, run by this skill, judges the whole change before
the push. The loop is **bounded**, every verdict is **recorded on the
issue**, and the maintainer is asked **only** for a stop category (below).
The reviewer CLI is invoked only through the script
`.github/scripts/adversarial-review.sh`; it reads the issue thread from the
packet the script builds, because `gh` does not work inside its read-only
sandbox. The review is **never blocked by tooling**: when the CLI cannot
run, the review moves to the PR, and when no reviewer is available at all
the work goes on with that fact recorded (*Layers*). Only a stop category
stops it.

### When it runs

```bash
bash .github/scripts/adversarial-review.sh <issue> --check   # → "run …" or "skip …"
```

`run` only when `CLAUDE.md` declares `adversarial-reviewer: codex` **and**
the effort is E2, E3, or E1 boosted by the `analyze` keyword list (whole
words). Not opted in, E0 and unboosted E1 never call the reviewer.

### Round limit

```bash
bash .github/scripts/adversarial-review.sh <issue> --limit   # → 1, 2 or 3
```

Default **2**. The only override is one line `adversarial-rounds: <n>`
(`1`–`3`) in the **approved plan comment**, and it counts only when the
approval is newer than the plan comment's last edit. Missing → 2;
invalid, repeated, or the plan edited after the approval → 2, and the
rejected value goes into the state comment's `blockers` note. The issue
body and any other comment never change it. The limit is written to the
state comment (`loop: … max <n>`) when the loop starts and is never
re-read; the script refuses a round past it.

### The loop

For `r = 1 … max`:

1. **Review** — `bash .github/scripts/adversarial-review.sh <issue> --round <r>`.
   Every round is a full review of `git diff origin/develop...HEAD` with
   all prior records. On exit `0` / `10` the script has posted the record
   `[adversarial review r<r>] <VERDICT> — reviewed <sha>` (an existing
   record for the same round and SHA is reused, never duplicated).
2. **Ends early** when the reviewer reports `APPROVE`, or a review with
   **zero open Bloqueantes** (the script's summary line says
   `bloqueantes=0`; it counts a Bloqueante sustained under
   `## Desacuerdos sostenidos` as open).
   Riesgos and Detalles need no further round: triage them once.
3. **Triage** every finding: **Accept** (fix), **Decline** (with
   evidence: `file:line`, the approved plan, or a prior `[decision]`), or
   **Defer** (`[follow-up]`). Nothing is auto-applied. A testable
   disagreement gets a check (test, script, grep); its result goes in the
   table. Post `[review response r<r>] — reviewed <sha>, head <sha>` with
   the table (ID · severity · triage · evidence or fix).
4. **Stop check** — before applying **any** accepted fix, ask whether it
   crosses a stop category. If it does, do not apply it: escalate
   (`[escalation: finding]`) at once.
5. **Fix** in new commits, then run the plan's `Verify` and record
   `verify pass|fail @ <head>`. A `fail` is fixed and re-verified.
   `code-review (code)` is **not** re-run for these fixes — the next round
   and `Verify` cover them.

Findings carry stable IDs (`r1-B2`). A Bloqueante you **decline or defer**
stays **pending** until the reviewer has seen your response in a later
round — your own triage never ends the loop. The reviewer keeps it only
with new evidence or by explaining why the response does not refute the
evidence already recorded (`## Desacuerdos sostenidos`); otherwise it
withdraws it.

### After the last round

If findings remain after round `max`, there is **no further review**.
Classify each open finding:

- **Stop category** → `[escalation: finding]`, `status: blocked`, no push.
- **Resolvable with project context** (repo, `CLAUDE.md` / `AGENTS.md`,
  the plan and its completion contract, prior `[decision]`s, project
  memory available to the session) → apply or decline it, run `Verify`,
  and post one `[decision]` per finding naming its ID, with both
  positions, the evidence and the `Verify` result. Then close the loop.
  These count as *resolved by implementer* in the state comment.

If `Verify` cannot pass after the last round, the contract cannot be met:
`[escalation: finding]`.

### Stop categories — the only reasons to ask the maintainer

| Stop and ask the maintainer | Continue, status report only |
|---|---|
| Resources: projected cost above ~300k tokens, rounds beyond the limit, or the loop budget exceeded | Non-critical disagreements resolved with project context |
| Money: paid services, plan upgrades, payment flows | Fixes both sides agree on within the approved plan |
| The project's foundational principles (declared in `CLAUDE.md`) | Riesgos and Detalles, plus `[follow-up]` |
| A review-driven change that leaves the approved plan into data, sources, publication, auth or schema | |
| Destructive actions outside the allow list (`.claude/settings.json`) | |

**Loop budget:** `max × 2 attempts × 540 s` of reviewer time. Going past
it is a resources stop.

### Layers — complementary, never blocking

The script exits `0` APPROVE, `10` REQUEST CHANGES, `20` reviewer missing,
logged out, failed or timed out, `21` unparseable verdict (already retried
once; the retry is not a round), `22` packet over 400 KB, `2` usage (a
round past the limit is never run; fix the call). A verdict counts only on
a clean reviewer exit with exactly one valid line under `## Veredicto`;
partial output is discarded — a failure is never a pass, and never a stop.

1. **Layer 1 — the reviewer CLI on this machine** (the loop above). State
   `reviewer: local`.
2. **Layer 2 — the reviewer on the PR.** When the CLI is not available
   here (web/mobile session) or a round exits `20` / `21` / `22`: do not
   stop. Set `reviewer: pr: <cause>` and `step pr` in the state comment
   (same round number) and go on with steps 6–8 as usual (sync check,
   rebase, `Verify`, push through the gate); `auto-pr.yml` opens the PR.
   Then, post-push:
   - Ask for the review with a PR comment that triggers the PR reviewer
     (for `adversarial-reviewer: codex`, the Codex GitHub app: `@codex
     review`).
   - **Fresh, not stale.** The review counts only if it was made on the
     PR's current head SHA: the review's `commit_id` (`gh api
     repos/{owner}/{repo}/pulls/<PR>/reviews`), or the `commit_sha` the bot
     keeps in its summary comment (`<!-- codex-review-state:v1 {…} -->`).
     A review of an earlier commit is stale: ask again. A bot that answers
     "no findings" with a reaction instead of a review counts only when its
     summary names the head SHA.
   - **Coverage.** Check the review against the plan's `Acceptance` items
     and the changed files. A gap is noted in the round record (`not
     covered: …`), not a reason to stop.
   - **Judge** the findings as in `code-review` → *External reviewer bot*
     (never auto-applied; Accept / Decline / Defer with evidence), record
     `[adversarial review r<r>] <APPROVE|REQUEST CHANGES> — reviewed <sha>`
     (findings on the PR → `REQUEST CHANGES`) and `[review response r<r>]`
     on the issue as in layer 1, run the *Stop check*, fix in new commits,
     `Verify`, push, and ask again for the next round. Same round limit
     and the same *After the last round*; at the end set `step closed`.
   - Wait for the bot a bounded time (about 10 minutes per round, checked
     every minute or two). If nothing arrives, fall to layer 3 with that
     cause; a late review is still caught by the *Pre-merge freshness
     check*.
3. **Layer 3 — no reviewer.** No CLI and no PR reviewer (or it never
   answered): go on. Set `reviewer: not run: <cause>` and `step closed`,
   put `adversarial review not run: <cause>` in `blockers`, and add
   `Adversarial review not run: <cause>.` to the PR's `## Verification`.
   `resume` reports it, and no one recommends the merge until the human
   has seen it.

Never `[escalation]` and never `status: blocked` for tooling: those are
for stop categories only.

### Stop (escalation)

Write in this order — each piece lets a later session rebuild the next:

1. **Escalation comment** on the issue:
   ```
   [escalation: finding] cycle <k>, round <r> — head <sha>
   Branch: <branch> (unpushed, or pushed when the review was on the PR)
   Open: <ID — finding — both positions>
   Options: A) … B) …
   Recommendation: …
   ```
2. **State comment** — `phase: blocked`,
   `escalation: finding c<k> r<r> @ <sha> comment <id>`, the
   exact `next step`.
3. **Label** `status: blocked`, **alongside** `status: in progress` (never
   instead of it).

In layer 1 the branch was never pushed: the escalation names branch and
head so the session that holds them can resume. In layer 2 the branch and
PR exist; the fix that crosses the category is what is not pushed.

### Recovery

`/resume #N` reports the stop and what recovery is possible. To continue
on the machine that holds the branch, ask the script what comes next:

```bash
bash .github/scripts/adversarial-review.sh <issue> --next "$(git rev-parse HEAD)"
```

- `recovery-pending …` — the blocked head is not reachable here; keep
  `status: blocked` and resume from the session that holds it.
- `repost-escalation …` — the state says blocked but its comment is
  missing: re-post a minimal escalation from the state and the round
  records, then link its id.
- `link-escalation <id>` — an escalation for this cycle, round and SHA
  exists but the state does not link it (a crash after posting): link it
  in the state comment; it is the active one.
- `blocked …` — clear the cause first (the maintainer's answer on the
  issue). Then, in this order: post
  `[escalation resolved] cycle <k>, round <r> — head <sha>` (same cycle,
  round and SHA as the escalation, plus one line on what cleared it); set
  `escalation: none` in the state comment; remove `status: blocked`. The
  resolution record is what tells a deliberately cleared stop apart from a
  crash before the state update — without it, `--next` would re-link the
  old escalation.
- `triage r<r>` — a verdict of this loop (it reviewed one of this loop's
  SHAs) without its own later response: redo the triage of that round.
  Records of an earlier cycle never count — round numbers restart after a
  *Re-run policy* reset. `verify` — head ≠ the verified SHA: run `Verify` again.
  `review r<r>`, `fix r<r>`, `close`, `push` — continue from there.
  `pr-review r<r>` — the review moved to the PR (layer 2): continue it
  there.

An escalation is **active** only if it is the one the state comment links
(or the `link-escalation` match); any other — including one followed by
its `[escalation resolved]` record — is historical.

### Push gate

```bash
bash .github/scripts/adversarial-review.sh <issue> --gate "$(git rev-parse HEAD)"   # 0 = open
```

Push only when the state comment shows `step closed`, a recorded closure
(the last verdict `APPROVE` or zero open Bloqueantes, or a `[decision]`
after the last round for every open Bloqueante ID — a Bloqueante the
reviewer sustains under `## Desacuerdos sostenidos` is open even when
`## Bloqueantes` is empty), no active escalation, and
`verify pass @ <sha>` equal to the SHA being pushed. With `reviewer: pr: …`
the gate also opens on `step pr` (the PR review needs the push) and with
`reviewer: not run: …` on `step closed`, without local records; `Verify`
on the pushed SHA and no active escalation still hold. A closed gate (exit
`3`) names the reason; fix it, never push around it. After a rebase the
SHA changes: `Verify` again, then the gate.

### Records

All on the **issue**, with neutral markers — the PR does not exist yet:
`[adversarial review rN]`, `[review response rN]`, `[decision]`,
`[escalation: finding]`, `[escalation resolved]`. They never name the reviewer tool or the
agent. (An older `[escalation: tooling]` record is read as historical.) A `[review response]` is an **argument, never a decision** — the
packet hands it to the reviewer as a position to judge, and so does any
`[decision]` posted after round 1 began. A *resolved by implementer*
`[decision]` is posted only after the last round, so it cannot suppress a
finding.

## State comment

Keep the issue's current state comment — the **most recently created**
comment carrying a `workflow:state` marker — up to date (format: AGENTS.md →
*State comment convention*). `start` writes **`v2`** (it adds the loop
fields) and rewrites a `v1` body as `v2` on its next write. Write it at each boundary below, **and on every stop**
(`phase: blocked`, the reason in `blockers`, the exact `next step`). Each
review verdict also bumps that mode's round in `reviews` (`plan APPROVE r1`,
`code REQUEST CHANGES r2`):

| When | phase | next step |
|---|---|---|
| step 1 done (create) | `in-progress` | branch |
| step 2 done | `in-progress` | plan review |
| step 3 verdict | `plan-review` (REQUEST CHANGES → `blocked`) | implement / revise plan |
| step 5 verdict | `code-review` (REQUEST CHANGES → `implementing`) | adversarial review / sync + push / fix findings |
| step 5b: loop starts, each review / triage / fix / verify, loop closed | `adversarial-review` | per `loop` (`step …`) |
| step 5b stop (stop category) | `blocked` (+ `escalation`) | the escalation's next step |
| step 5b hand-off to the PR / no reviewer | `adversarial-review` (`reviewer: pr: …` / `not run: …`) | push, then the PR review / push |
| post-push, PR confirmed | `pushed` | human review → freshness check → merge |

With `gh`, create once, then edit the current one in place (no temp files —
only `gh` calls the allowlist already grants):

```bash
N=<issue>
STATE='<!-- workflow:state v2 -->
**Workflow state**
- phase: in-progress
- last step: 1 — In Progress
- branch: —
- pr: —
- reviews: plan —; code —
- loop: —
- reviewer: —
- review report: —
- escalation: none
- blockers: none
- next step: create the branch
- follow-ups: none
- updated: <ISO-8601 timestamp>'
# Comments come oldest first and --jq runs once per page: collect every
# match and keep the last one — the most recently created.
IDS=$(gh api "repos/{owner}/{repo}/issues/$N/comments?per_page=100" --paginate \
  --jq '.[] | select(.body | startswith("<!-- workflow:state v")) | .id')
ID=${IDS##*$'\n'}
if [ -n "$ID" ]; then
  gh api -X PATCH "repos/{owner}/{repo}/issues/comments/$ID" -f body="$STATE"
else
  gh issue comment "$N" --body "$STATE"
fi
```

During step 5b the loop fields carry what a later session needs to resume
without the chat:

```
- loop: cycle <k>; max <n>; round <r>; step <review|triage|fix|verify|pr|closed>; reviewed <sha>; head <sha>; verify <pass|fail|—> @ <sha>
- reviewer: local | pr: <why not here> | not run: <cause>
- review report: accepted <n>, declined <n>, deferred <n>, resolved by implementer <n>
- escalation: none | finding c<k> r<r> @ <sha> comment <id>
```

`cycle` is 1 on the first loop of the issue and grows by one when a loop
starts again after a *Re-run policy* reset. Update `step` **before** acting
on it (posting the review moves it to `triage`; the response to `fix`; the
last commit to `verify`; a pass on the last round, or an early end, to
`closed`).

The state comment summarizes; it never replaces a `[decision]` or
`[follow-up]` comment, and it is never mirrored to the PR.

## Re-run policy

Before doing any work, **check whether this issue already has start
artifacts in flight**:

- A branch on the remote matching `<type>/<issue>-*` for this issue
  number (any type prefix).
- An open PR linked to this issue (head ref matches the same pattern,
  or PR body contains `Closes #<issue>`).
- A `status: in progress`, `status: in review` or `status: blocked`
  label.

If **any** of those exists, refuse loud. A silent re-run would diverge
the in-session work from the canonical surfaces (branch, PR, labels),
which is fail-silent and harder to recover from than a clean re-do.

Stop and reply:

> Issue #N already has a `/start` branch / PR / status label in
> flight. Silently re-running would diverge what I produce in this
> session from what the issue and remote record.
>
> If you want to redo the implementation, clean the canonical state
> first:
>
>   1. Close the open PR (if any). **Note**: closing a PR without
>      merging does NOT trigger `project-status.yml`'s move-back —
>      it only runs on merged PRs. So the next step is required even
>      when there is no PR yet.
>   2. Delete the existing branch locally and on the remote
>      (`git branch -D <branch>` + `git push origin :<branch>`).
>   3. Move the issue back to `status: ready` — remove the in-flight
>      labels and add `status: ready` back. Per the repo's contract
>      (AGENTS.md → Required labels), every open issue must carry a
>      status label:
>      ```bash
>      gh issue edit <issue-number> \
>        --remove-label "status: in progress" \
>        --remove-label "status: in review" \
>        --remove-label "status: blocked" \
>        --add-label "status: ready"
>      ```
>   4. **If a Project v2 board is configured**, also move the issue back
>      to the `Ready` column — labels alone won't reset the board because
>      `project-status.yml` only handles merged PRs:
>      ```bash
>      OWNER=$(gh repo view --json owner -q .owner.login)
>      NUMBER=$(grep -E '^PROJECT_NUMBER=' .github/project.env 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '[:space:]')
>      NUMBER=${NUMBER:-$(gh variable get PROJECT_NUMBER 2>/dev/null || echo "")}
>      if [ -n "$NUMBER" ]; then
>        OWNER="$OWNER" NUMBER="$NUMBER" \
>          REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" \
>          ISSUE="<this-issue-number>" STATUS="Ready" \
>          bash .github/scripts/project-status-set.sh
>      fi
>      ```
>   5. Re-run `/start #N`.
>
> If you only want to add more commits to the existing branch, do
> that directly — don't re-invoke `/start`. To see where the issue
> stands first, run `/resume #N` (read-only).

The engineer or tech-lead owns the cleanup decision; the skill never
auto-deletes branches or PRs.

## External output style (commits + PR body)

The rich context lives **internally** — issue comments, analyze plans, and
code-review comments are all on the GitHub issue and PR (accessible to
authorized contributors but separate from the deliverable itself).
Externally-visible artifacts (commit messages, PR title/body, documentation
produced as the issue's deliverable) must be concise and must not reference
the workflow's internal machinery. Their audience is collaborators reviewing
the diff, not the orchestration process that produced it.

### Commit messages

- **Subject**: Conventional Commits (`<type>(<scope>): <subject>`),
  max 72 chars. Imperative mood.
- **Body**: optional. Only if it adds info the subject cannot capture
  (rollback hint, breaking change marker, security implication). Max ~3
  lines. **Never copy the analyze plan into the commit body.**

If a commit's body would be more than 3 lines of summary, that's a signal
to split the work into multiple commits, not to fatten the message.

### PR body

Suggested skeleton:

```
<1-2 sentences: what changed + why>

## Changes
- <bullet 1>
- <bullet 2>
- ... (5–8 bullets, up to ~10 if strictly needed, file/area/concept level)

## Verification
<1-3 lines: the plan's Verify command(s) or manual: check(s) → observed result; build, tests>

Closes #<issue-number>
```

Do **not** dump the issue body, the analyze plan, full file inventories,
or "out of scope" lists into the PR description. The analyze plan lives on
the GitHub issue; collaborators who land on the PR don't need it to
understand the change.

Target: ~25 lines total across all commit bodies + PR body combined for any
single issue (~30 if the change is genuinely complex). If the engineer feels
the work needs more context to be reviewable, the issue should probably be
split into smaller pieces.

### Override: test output in the PR body

The `code-review` skill says "Run them locally; paste output in the
PR" — that guidance assumed the PR body was the only durable verification
trail. In the GitHub-driven flow the `code-review` skill runs at **step 5,
before the push at step 8**, so no PR exists yet. Test output is in-session
context during the review step. Therefore:

- Run tests locally as required by `code-review`. Non-negotiable.
- In the PR body, summarize the verification in 1-3 lines — e.g.
  `unit + integration green locally; lint + typecheck pass`. Do **not**
  paste raw test output, coverage tables, or terminal dumps into the PR
  body.
- If reviewers need the full output, post it as a **PR comment** after the
  PR opens — not in the body.

### Anti-leak rule (no workflow references in external artifacts)

External-facing artifacts must not reference the workflow's internal
machinery. Collaborators reviewing the diff should see clean, conventional
commit messages and PR bodies — not the orchestration scaffolding that
produced them.

**Forbidden in any external artifact**:
- Skill names invoked during the workflow (`/analyze`, `/start`,
  `/code-review`, `/review-pack`, etc.).
- Status label values used as workflow references (e.g.,
  `status: ready`, `status: in progress`, `effort/E2`) — if a change's
  state is worth mentioning, describe it in plain language.
- Meta-commentary about the orchestration process ("as per the analyze
  plan", "skipping code-review for E0", etc.).
- Agent / tool attribution — `Co-Authored-By: Claude` (or any AI agent)
  trailers, `🤖 Generated with …` footers, or any mention of Claude,
  Codex, or the assistant that produced the change. Some tooling appends
  these automatically; strip them from commit messages, PR titles/bodies,
  and comments. The deliverable reads as the engineer's own work.

**Does not apply to**:
- The workflow's own records on the **issue** thread — the plan, the
  `approved` comment, `[decision]` / `[follow-up]` breadcrumbs,
  `[decision log]` comments (on the issue or the PR), review
  verdicts posted on the issue, the adversarial-review records
  (`[adversarial review rN]`, `[review response rN]`,
  `[escalation: finding]`) and the state comment. The issue is
  where the workflow lives; the rule protects the deliverable (commits,
  branch, PR, docs), not those records. Agent and tool attribution stays
  forbidden there too: the markers are neutral and the records never name
  the reviewer tool or the agent.
- `Closes #N` in PR bodies — this is the standard GitHub convention for
  linking a PR to its issue and should be used.
- Any repo whose subject **is** this workflow itself (e.g.
  `workflow-template`, forks, or repos whose docs legitimately describe
  the workflow). In those repos, naming skill names is required in the
  appropriate files. Apply judgment: if a commit edits a skill spec,
  mentioning `/start` is required; if it lands an unrelated feature, the
  anti-leak rule still applies to that feature's commit and PR body.

**Applies to**:
- Commit subjects and bodies.
- Branch names.
- PR titles and descriptions.
- Documentation, guides, READMEs, runbooks produced as part of the
  issue deliverable.
- Any other artifact visible to collaborators in the remote (release
  notes, replies on PR comments, etc.).

## Hard rules

- Never push to `develop` or `main` directly.
- Never use `--force` or `--no-verify`.
- Never skip `code-review (plan)` — even for E0 changes inside `start`.
- A plan `code-review (plan)` rejects stops `start` at once; `code-review
  (code)` gets at most 2 `REQUEST CHANGES` before *After the last round*.
- Never run more adversarial rounds than the limit recorded at loop start,
  never treat a tooling failure as a pass (nor as a stop: fall back a
  layer), and never push without the push gate when step 5b ran.
- Never apply a review-driven fix that crosses a stop category — escalate.
- Once the state comment exists (step 1), never stop without updating it
  (`phase: blocked` + the exact next step). Precondition failures and
  *Re-run policy* refusals happen before step 1 and write nothing.
- If `start` is invoked on an issue without an approved plan, refuse and
  point the human at `analyze`.
- Never re-run silently when start artifacts (branch / PR / in-flight
  status) already exist for the issue. See "Re-run policy" above.
- Never copy the issue body, analyze plan, or code-review comments
  verbatim into commit messages or PR body. External outputs are concise
  per the "External output style" section above.
- Never reference workflow internals (skill names, status labels, workflow
  process meta-commentary) in any external artifact — commits, branch
  names, PR title/body, or documentation produced as part of the
  deliverable. See the "Anti-leak rule" section under External output
  style.

## Overnight lane mode

Active when the run's prompt says *Overnight lane run* (the runner
`.github/scripts/overnight-lane.sh` also sets `WORKFLOW_LANE=overnight`).
The maintainer opted the issue in with the `lane/overnight` label; nobody
is watching. Everything above applies, with these changes:

- **Approval.** On an issue with the label, a `[lane approval] plan <id>`
  record that names the **latest** plan comment counts as the approval.
  Only the runner posts it, after an APPROVE plan review; never post
  `[lane approval]` or `[plan review]` yourself.
- **Step 1, board.** Apply the `status:*` labels only; do not run
  `project-status-set.sh` (`project-status-labeled.yml` moves the card).
  The lane profile denies the script and every `gh api` write.
- **State comment.** Post a new state comment at each boundary instead of
  editing the current one (readers take the most recently created).
- **Profile.** The runner opens the session on the plan's `Exec` profile
  (`sonnet/medium` when absent or not valid in the lane, where `xhigh` and
  `max` never are). Launch the `implementer` subagent with that same
  profile, or with the one in the latest state comment when an earlier
  session already escalated, and escalate as usual.
- **Step 5b runs for every effort** — `--check` answers `run lane …` when
  the repo opted in. The runner merges only on a reviewer `APPROVE` on the
  PR head, so a skipped review leaves the PR open.
- **Never wait for an answer.** Where this skill would ask the human,
  post `[lane] needs the maintainer: <question>` on the issue, update the
  state comment (`phase: blocked`, the question as `next step`), and end.
  A stop category is still `[escalation: finding]` + `status: blocked`.
- **Re-run.** In lane mode *Re-run policy* does not refuse: each session
  starts fresh, so a branch, PR or status from an earlier session of the
  lane is the expected starting point. Check out the issue branch, read
  the latest state comment and continue from its `next step` (in step 5b,
  from `adversarial-review.sh --next`). The prompt may name what still
  blocks the merge (Verify, CI, a review not on the PR head): fix that.
- **Never merge.** Stop after *Post-push*; the runner checks Verify, CI,
  the review and the diff size, and merges or leaves the PR open.

## MCP / web-session overrides

Apply this section **instead of** the `gh`/sidecar mechanics in the body
when you are in a web/mobile session without an authenticated `gh`. `git`
still owns version control; only the GitHub API mechanics differ. The
*what* of every step is unchanged.

### Tooling contract

- **Resolve tools by capability, not prefix.** The canonical GitHub MCP
  names used here (`get_issue`, `get_issue_comments`, `update_issue`,
  `list_pull_requests`, `get_pull_request`, `get_pull_request_reviews`,
  `get_pull_request_comments`, `get_pull_request_status`)
  may be exposed under a server-specific prefix — match by name suffix.
- **No GitHub MCP server connected → fail loud.** Stop and tell the human:
  connect the GitHub MCP integration, or run this issue in a desktop
  session where `gh` is available.
- **Field discipline (token efficiency).** Pick the narrowest tool; cap
  page sizes on list calls; extract only the fields each step needs. Never
  re-fetch an object already read this session. Never quote a full MCP
  payload into the conversation, a commit, or a PR body.

### Step overrides

- **Preconditions** — read the `status:*` / `effort/*` labels with
  `get_issue` (keep `labels[].name` only). Read the approval thread with
  `get_issue_comments` (author + body only) and confirm a maintainer
  `approved` comment exists. `git fetch origin` / `git push --dry-run`
  preconditions are git-native and run unchanged.
- **Step 1 (In Progress)** — apply `status: in progress` / remove
  `status: ready` with read-modify-write (most servers' `update_issue`
  replaces the full label set: take the names you already read, swap the
  two, write back; prefer dedicated add/remove-label tools if present). Do
  **not** invoke the sidecar and do **not** mutate the board from the
  session — `project-status-labeled.yml` moves the card from the label
  event, reading the number from `.github/project.env`.
- **Steps 2, 4, 6, 7, 8** — git-native (branch, commit, sync check,
  rebase, push), unchanged. The `implementer` subagent works the same here.
- **Split approval, epics, delivery groups** — when `epic.sh` cannot run,
  apply its rules by reading the comments: the split approval is the latest
  `[split proposal]` on the issue named in the piece's
  `<!-- workflow:split #<orig> <Sk> -->` marker, followed by a dedicated
  maintainer `approved` newer than its last edit, where `<Sk>` is an E0/E1
  piece with its plan inline; the group is the latest maintainer
  `[delivery group]` comment on the primary (first number = the primary, at
  most 3). Refuse an issue labelled `type/epic`.
- **State comment** — create it with `add_issue_comment`. If the server has
  no tool to edit a comment, post a **new snapshot** at each boundary
  instead of editing — the current state is the most recently created
  comment carrying the marker, so readers and later CLI edits stay
  consistent.
- **Steps 3 & 5 (reviews)** — invoke `code-review` (same skill); in
  `code` mode its toolchain preconditions apply (see that skill's
  MCP appendix).
- **Step 5b (adversarial review)** — the reviewer CLI does not exist in a
  web/mobile session. When step 5b is required (`--check` → `run`; read
  `CLAUDE.md` and the labels directly if the script cannot run), go
  straight to layer 2 (*Layers*): state snapshot with `reviewer: pr: no
  reviewer CLI in this session` and `step pr`, then steps 6–8 as usual
  (the gate's conditions checked by reading the state comment if the
  script cannot run), then request the review on the PR with `add_issue_comment` on the
  PR number and read it with `get_pull_request_reviews` (keep `commit_id`,
  `state`, `body`) + `get_pull_request_comments`. Layer 3 as in the body.
- **Post-push: confirm the PR.** `auto-pr.yml` is still the sole creator —
  do **not** call `create_pull_request`. Poll `list_pull_requests`
  (state=open; keep `number`, `head.ref`, `state`) for up to 30s / 6 × 5s,
  matching the head branch **locally** by comparing `head.ref` to your
  branch — do not filter by `head: <owner>:<branch>`, since PRs opened by
  `github-actions[bot]` are not returned by that server-side filter. If the
  PR is still absent after 30s, check for a pending `auto-pr` run
  (`list_workflow_runs` for "Auto PR", `status: in_progress`/`queued`);
  wait up to another 30s. Only if polling times out **and** no run is
  pending/succeeded, fall back to `create_pull_request`; treat a 422
  "already exists" as success and re-fetch with `list_pull_requests`.
- **Post-push: confirm In Review.** Re-read labels with `get_issue` (keep
  `labels[].name`) and verify `status: in review` appears; if absent after
  30s, post a warning comment noting the label was not observed.
- **Post-push: fill the verification slot.** Read the PR body with
  `get_pull_request`, substitute the `<!-- start fills here -->`
  placeholder with the 1–3 line verification summary, and write it back
  with `update_pull_request`. If the placeholder is absent (older
  `auto-pr.yml`), append a fresh `## Verification` section instead.
- **Post-push: decision log.** Post each `[decision log]` comment with
  `add_issue_comment` on the PR number. Same rules as the body.
- **Post-push: watch CI** via the PR's check results
  (`get_pull_request_status` or the server's check-runs tool — keep check
  names + conclusions only).
- **Pre-merge freshness** — re-read the PR immediately before merge:
  `get_pull_request_reviews` (review summaries), `get_pull_request_comments`
  (the inline review-thread comments — distinct from issue comments and the
  surface an async bot posts to), and `get_pull_request_status` (checks).
  Evaluate anything that landed since the last review. Same *what* as the
  body's *Pre-merge freshness check*; only the read mechanics differ.
- **Re-run cleanup** — close the open PR with `update_pull_request`
  (state `closed`) or the UI; delete the branch
  (`git branch -D <branch>` + `git push origin --delete <branch>`); swap
  labels back to `status: ready` with read-modify-write. The board
  move-back is automatic (re-applying `status: ready` triggers the labeled
  workflow). No manual board step, no sidecar.
- **Re-run remote-branch scan** — find an in-flight branch with
  `git ls-remote --heads origin | grep -E '/(feat|fix|docs|refactor|chore|test)/<issue>-'`
  (no MCP call needed); check for its open PR with `list_pull_requests`.
