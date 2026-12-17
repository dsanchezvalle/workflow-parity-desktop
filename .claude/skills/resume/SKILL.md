---
name: resume
description: Rehydrate an in-flight issue in a fresh session from GitHub — the issue's state comment, labels, decision/follow-up breadcrumbs, branch, and PR — and report the next step. Read-only; never edits, comments, pushes, or relabels. Use when the user says "/resume <issue>" or wants to pick up an issue after a session restart, especially when `start` refuses to re-run because a branch/PR/status label already exists.
---

# resume

Rebuilds the picture of an in-flight issue from the canonical surfaces and
presents it — **not** acting on it. The previous session's in-memory context is
gone; the durable state lives on GitHub (issue, comments, labels, PR) and in
git (branch, commits).

## Inputs

- Issue number or URL (required). From a URL take the trailing number; a URL
  for another repository is out of reach (`{owner}/{repo}` is this repo): stop
  and say so.

## Source-of-truth rule

The surfaces win over any memory of the chat. Read in this order:

1. **Issue** — title, body, labels (`status:*`, `effort/*`, `type/*`).
2. **State comment** — the current one: the **most recently created** issue
   comment whose body starts with `<!-- workflow:state v1 -->` or
   `<!-- workflow:state v2 -->` (see AGENTS.md → *State comment convention*;
   older ones are snapshots from a surface that cannot edit). `v2` adds the
   adversarial-review fields (`loop`, `reviewer`, `review report`,
   `escalation`). It is a
   summary, not the truth: when it disagrees with labels, branch or PR, the
   surfaces win and the mismatch is reported. An unknown version marker
   (`v3`…) is reported and ignored. No state comment
   (an issue started before it existed) is reported, and the next step comes
   from the surfaces alone.
3. **Comment timeline** — the approved plan (`analyze` comment + the
   `approved` comment), `[decision]` breadcrumbs (they amend the agreement),
   `[follow-up]` comments (they do **not** — out-of-scope work kept out of
   this issue), `[decision log]` comments (they do **not** either — changelog
   records), `code-review` verdicts posted on the issue, and the
   adversarial-review records: `[adversarial review rN]` (verdicts),
   `[review response rN]` (the implementer's **argument** — never a
   decision, never part of the agreement), `[escalation: finding]` (an
   older `[escalation: tooling]` is historical) and `[escalation resolved]`
   (a stop cleared on purpose).
4. **Branch** — `<type>/<issue>-*` on the remote and its commits since the
   fork point with `develop`.
5. **PR** — open or merged PR for that branch: state, checks, reviews, and
   inline review comments.

```bash
N=<issue number>
gh issue view "$N" --json title,body,labels,state
gh api "repos/{owner}/{repo}/issues/$N/comments?per_page=100" --paginate \
  --jq '.[] | {id, user: .user.login, author_association, created_at, updated_at, body}'
# remote branch for this issue, and how far it is from develop
gh api "repos/{owner}/{repo}/git/matching-refs/heads/" \
  --jq ".[].ref | select(test(\"^refs/heads/[a-z]+/$N-\"))"
gh api "repos/{owner}/{repo}/compare/develop...<branch>" \
  --jq '{ahead_by, behind_by, commits: [.commits[].commit.message | split("\n")[0]]}'
gh pr list --state all --head "<branch>" --json number,state,headRefName,baseRefName,mergedAt,closedAt,url
# branch already deleted (merged): find the PR by its closing reference
gh pr list --state all --search "\"Closes #$N\" in:body" --json number,state,headRefName,baseRefName,mergedAt,closedAt,url
gh pr view <PR> --json state,isDraft,reviews,comments,statusCheckRollup
# unresolved review threads (REST inline comments carry no resolved state);
# --paginate follows pageInfo/$endCursor, one output line per unresolved thread
gh api graphql --paginate -F owner='{owner}' -F repo='{repo}' -F pr=<PR> -f query='
  query($owner: String!, $repo: String!, $pr: Int!, $endCursor: String) {
    repository(owner: $owner, name: $repo) { pullRequest(number: $pr) {
      reviewThreads(first: 100, after: $endCursor) {
        pageInfo { hasNextPage endCursor }
        nodes { isResolved isOutdated
          comments(first: 1) { nodes { author { login } path body } } } } } } }' \
  --jq '.data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved | not) | .comments.nodes[0] | {path, author: .author.login}'
```

**Which PR.** Either lookup can return several. Keep those based on `develop`,
then take the open one; with none open, the most recently merged; with none
merged, the most recently closed. Two open PRs: report the ambiguity and do
not recommend merge.

**CI** from `statusCheckRollup`, per entry — a check run has
`status` + `conclusion`, a commit status has `state`:

- passing: conclusion `SUCCESS`, `NEUTRAL` or `SKIPPED`; state `SUCCESS`;
- pending: status not `COMPLETED`; state `PENDING` or `EXPECTED`;
- failing: any other conclusion (`FAILURE`, `ERROR`, `CANCELLED`,
  `TIMED_OUT`, `ACTION_REQUIRED`, `STARTUP_FAILURE`, `STALE`, …); state
  `FAILURE` or `ERROR`.

Overall: no entries → `missing`; any failing → `failing`; else any pending →
`pending`; else `green`. An entry that fits none of these makes CI
`unknown`.

All calls are `gh` reads against the remote. Do **not** `git fetch`, check
out, or pull — the engineer decides whether to sync the local clone.

**Approval** is valid only as `start` defines it: a dedicated comment whose
point is the approval (`approved`), from a maintainer (`author_association` `OWNER`,
`MEMBER` or `COLLABORATOR`). When the agent posts with the maintainer's own
account, identity cannot tell the two apart: count only a comment whose
point is the approval, and report any other comment containing the word
(e.g. a status line such as "Plan approved. Moving to In Progress.") as
suspect rather than as approval.

## Derive the next step

From the surfaces, **first matching row wins** (the state comment only adds
detail — a `phase: blocked` note is reported when no row below shows later
progress):

Before the table (AGENTS.md → *Macro triage*): an issue labelled
`type/epic` is never resumed — report its sub-issues (open / closed, and
which one is in flight) and resume that one instead. A member of a
`[delivery group]` other than the primary is resumed through its primary
(`[grouped] delivered with #N`). A `[split proposal]` with no `[split
applied]` after it: with a dedicated approval newer than the proposal,
the next step is `epic.sh split <N> --apply`; otherwise the human approves
or asks for changes. An E0/E1 piece of an applied split counts as approved
when `epic.sh approval <N>` says so (row 14).

| # | Surfaces | Next step |
|---|---|---|
| 1 | PR merged | Issue closed: nothing — done (report the merge). Issue still open (e.g. reopened): report the mismatch; the human decides whether to close it or keep it open. |
| 2 | issue closed, no merged PR | Report as **closed / unmerged**; the human decides (reopen or leave). |
| 3 | issue open, PR closed without merge | Report the PR as **closed / unmerged**; the human decides (reopen the PR, or clean up per `start` → *Re-run policy* and restart). Never recommend a push. |
| 3b | PR open, `status: blocked` | **Stopped for the maintainer** during the review on the PR (layer 2): report the active escalation (its open findings, options, recommendation), the PR and its head; the fix that crosses the stop category was not pushed. Recovery as in row 10b. Never recommend merge or a push. |
| 4 | PR open, draft | Finish the work and mark it ready — never recommend merging a draft. |
| 5 | PR open, CI `failing` | Fix CI on the branch. |
| 6 | PR open, CI `pending` | Wait for the checks, then resume again. |
| 7 | PR open, CI `missing` or `unknown` | Report it; the human checks CI on GitHub. Do not recommend merge. |
| 8 | PR open, unresolved review threads | Judge them (see `code-review` → *External reviewer bot*). |
| 9 | PR open, thread resolution unknown | Human inspects the threads on GitHub. Do not recommend merge. |
| 9b | PR open, state `reviewer: pr: …` and loop `step` not `closed` | The adversarial review moved to the PR and is not finished: continue it there (`start` → *Adversarial review* → *Layers*, layer 2 — a review counts only on the current head SHA). Do not recommend merge yet. |
| 10 | PR open, CI `green`, no unresolved threads | Human: pre-merge freshness check, then merge. With `reviewer: not run: …` in the state, say first **«adversarial review not run: <cause>»** and recommend the merge only once the human has seen it. |
| 10b | `status: blocked`, no PR | **Stopped for the maintainer.** Report the active escalation (the one the state comment's `escalation` links; any other — or one followed by its `[escalation resolved]` record — is historical), its open findings, options and recommendation, and the branch + head it names. Recovery happens on the machine that holds that head: there, `bash .github/scripts/adversarial-review.sh <N> --next <head>` names the next action (`recovery-pending` → keep the label; `repost-escalation` / `link-escalation` → repair the record; `blocked` → clear the cause, post `[escalation resolved]`, set `escalation: none`, then remove the label). Never recommend a push. |
| 11 | branch `ahead_by > 0`, no PR | Finish implement → `code-review (code)` → adversarial review if it applies → push (through the push gate when the loop ran). |
| 12 | branch `ahead_by = 0` | Plan review, or revise the plan if its last review was REQUEST CHANGES. |
| 13 | no remote branch, no PR, `status: in progress` or `status: in review` label | **Interrupted `start`** (stopped before the first push). Report what GitHub cannot show: the local branch (the state comment's `branch`, if any), unpushed commits, the working tree. Two ways on: (a) on the machine that has the local branch, check it against the state comment, then follow the state comment's `next step` (with a `loop` in it, `bash .github/scripts/adversarial-review.sh <N> --next <head>` names the step — a verdict without its response means redo that triage; head ≠ the verified SHA means `Verify` again), clearing any `blockers` first (with no state comment, work it out from the local branch); (b) otherwise clean up per `start` → *Re-run policy* (label back to `status: ready`), then `/start #N` once a valid `approved` exists. Never a bare `/start #N` while the label remains — `start` refuses it. |
| 14 | no branch, `status: ready`, valid `approved` | `/start #N`. |
| 15 | no branch, any other or no status label, valid `approved` | Human sets the label to `status: ready` — `start` only removes that one, so a stale label would stay — then `/start #N`. |
| 16 | no valid `approved` | Human approves the plan (`/analyze #N` first if no plan exists). |

## Report in chat

```
✓ Issue #<N> rehydrated

  title:  <title>
  status: <status label>    effort: <effort>    type: <type>
  branch: <name or —>    PR: <#N state (draft?) or —>    CI: <green / pending / failing / missing / unknown / —>

  Current agreement:
  <2-6 lines: plan as amended by [decision] breadcrumbs>

  State:       <phase, last step, updated — or none (issue predates it) / unsupported vN ignored>
  Loop:        <cycle, round r of max, step, verify @ sha, report — or — ; reviewer local | pr: … | not run: …; escalation (active) or none>
  Reviews:     <plan: verdict rN or —; code: verdict rN or —; unresolved threads: N or none>
  Follow-ups:  <one line per [follow-up] comment, or none>

  ⚠ Mismatches:
  <state comment vs surfaces, commits newer than the state comment,
   labels vs PR state — or omit this block>

  Next step:
  <one line>
```

End there. Do **not** implement, fix, comment, relabel, or update the state
comment — `resume` is read-only by contract.

## Hard rules

- Never write to GitHub or git (no comments, labels, pushes, fetches,
  checkouts).
- Never treat a `[follow-up]` as part of the agreement.
- Never trust the state comment over the surfaces; report the disagreement.

## MCP / web-session overrides

Same contract with the GitHub MCP read tools when `gh` is unavailable:
`get_issue`, `get_issue_comments`, `list_branches`, `list_pull_requests`,
`get_pull_request_reviews`, `get_pull_request_comments`,
`get_pull_request_status`, plus the server's branch / commit-compare tools
if it has them. When it cannot compare a branch with `develop`, report
commits as unknown rather than guessing rows 11–12; when it cannot read
thread resolution, report review threads as unknown (row 9) rather than
guessing rows 8 and 10.
