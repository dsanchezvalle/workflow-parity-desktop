---
name: analyze
description: Triage a GitHub issue, classify it E0–E3, and post a sized plan as a comment. Works in both desktop (gh CLI) and web/mobile (GitHub MCP) sessions via capability detection. Use when the user says "analyze #N", "triage this issue", or pastes an issue URL and asks how to approach it.
effort: medium
---

# analyze

Read the issue, decide effort, post a plan. Do **not** create branches or
write code.

> **One skill, two surfaces.** The body below is the desktop path
> (authenticated `gh` CLI). In a web/mobile session without `gh`, read the
> body for *what* each step does, then apply the **MCP / web-session
> overrides** appendix at the end for *how* to do it — same labels, same
> artifacts, same board outcome.
>
> **Capability detection.** If an authenticated `gh` is available, follow
> the body as written. If not, and a GitHub MCP server is connected, follow
> the appendix. If neither is available, stop and say so.

## Inputs

- Issue number or URL (required).
- Repo context: `CLAUDE.md`, `AGENTS.md`, recent commits if relevant.

## Macro check (before sizing)

Ask first whether the issue is one piece of work. Read AGENTS.md →
*Macro triage* for the signals (several asks, mixed risk, an open epic that
fits, growth, an explicit "split #N") and the decision rules. List open
epics only when the issue could belong to one:

```bash
gh api "repos/{owner}/{repo}/issues?labels=type/epic&state=open&per_page=100" --paginate \
  --jq '.[] | select(.pull_request | not) | "#\(.number) \(.title)"'
```

- **No signal, or the rules say one issue** → go on below. Nothing else
  changes: a lone E0 gets the same comment and labels as always.
- **Several issues or an epic** → post a `[split proposal]` (format in
  AGENTS.md → *Macro triage*) **instead of** the plan, apply
  `status: ready` and no `effort/*` label, and stop. In it, size every
  piece with the table below; E0/E1 pieces carry their plan inline, E2/E3
  pieces say `Plan: none`. Check the proposal before posting it:
  `bash .github/scripts/epic.sh split <N>` must report only the missing
  approval.
- **An open epic fits** → say so in **Open questions** (or as a reused
  `### Sk — #N` piece in a proposal): it is a suggestion for the human.

After the human's dedicated `approved` (newer than the proposal's last
edit), run `bash .github/scripts/epic.sh split <N> --apply` and report the
`[split applied]` line. A request to drop or move pieces gets a revised
proposal (same piece ids), never an apply. Each E2/E3 piece then gets its
own `analyze`; E0/E1 pieces are ready for `start`.

## Output (one issue comment)

1. **Restatement** — one sentence in your own words.
2. **Effort** — `E0`, `E1`, `E2`, or `E3`, with a one-line reason.
3. **Plan** — sized per effort, see below.
4. **Open questions** — bullets, if any. Empty section if none.

Apply two labels:

- `effort/E0`, `effort/E1`, `effort/E2`, or `effort/E3` (one of).
- `status: ready` — signals "plan posted, awaiting human approval".

Both names must match exactly; the setup creates them verbatim.

If a Project v2 board is configured, also mirror the move onto it. **First
ensure the issue is already a board item** — `project-status-set.sh` updates
the Status field but does not add the issue if it is absent. Add it
explicitly before calling the sidecar:

```bash
OWNER=$(gh repo view --json owner -q .owner.login)
# Project number: prefer the committed .github/project.env, fall back to
# the legacy PROJECT_NUMBER repo variable (pre-v1.11 installs).
NUMBER=$(grep -E '^PROJECT_NUMBER=' .github/project.env 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '[:space:]')
NUMBER=${NUMBER:-$(gh variable get PROJECT_NUMBER 2>/dev/null || echo "")}
if [ -n "$NUMBER" ]; then
  # Ensure the issue is on the board before setting its status.
  gh project item-add "$NUMBER" --owner "$OWNER" \
    --url "$(gh issue view <this-issue-number> --json url -q .url)"
  OWNER="$OWNER" NUMBER="$NUMBER" \
  REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" \
  ISSUE="<this-issue-number>" STATUS="Ready" \
    bash .github/scripts/project-status-set.sh
fi
```

`project-status.yml` only mirrors `In Review` and `Done` — it runs on PR
events, which don't exist yet at `analyze` time. (Where the server-side
`project-status-labeled.yml` is installed, applying `status: ready` also
moves the board; the sidecar call above stays as the desktop primary and
the two are idempotent.)

## Effort classification

| Level | Trigger                                                                            | Plan shape                                                                                          |
| ----- | ---------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| E0    | Typo, single-line fix, doc tweak, label rename, copy change.                       | No plan. One-paragraph guidance + a `Verify:` line.                                                 |
| E1    | Single file or two tightly coupled files. Clear, isolated.                         | Short plan: what, where + completion contract.                                                      |
| E2    | Multi-file within one domain. New endpoint, new component, refactor of one module. | Standard plan: goal, files, approach, test plan, rollback + completion contract.                    |
| E3    | Touches a domain in ``. Or: cross-cutting, public-API, data shape.   | Full plan + **Business impact** section + explicit risks + verification steps + rollback procedure + completion contract. |

When unsure between two levels, pick the higher one.

### Keyword booster (soft signal)

When the issue title or body contains any of the following, lean toward
the higher level when in doubt:

- `breaking`, `breaking change`
- `security`, `vulnerability`, `CVE`
- `migration`, `migrate`
- `production data`, `prod data`
- `auth`, `authentication`, `authorization`
- `rollback`, `revert`

This is a **booster**, not a hard trigger — it pairs with the existing
"when unsure between two levels, pick the higher one" rule. It catches
issues where the diff is small but the context is risky.

## Model and effort

Planning runs on `opus`/`medium` (AGENTS.md → *Model and effort per phase*).
This skill sets the effort; the model is the session's, so recommend opening
the analysis session on Opus when it runs on another model.

**Raise it** when the level is E2/E3 or the change touches business logic at
any level: have the `Plan` subagent draft the plan with `model: opus` and
`effort: high`. Give it the issue, the decisions in the thread, the files you
already read, the template and *Completion contract* below, and tell it to
read `CLAUDE.md` and `AGENTS.md`. Check its draft against the code, then post
it yourself. If the subagent cannot run, plan here.

With `premium-model: fable` in `CLAUDE.md`, E3 and business-logic planning
may use `fable` instead of `opus`. With `off`, or no such line, never use it
or propose it.

### `Exec` line

Every plan, E0 included, ends with one line: the model and effort that will
write the code.

| Change | `Exec` |
| --- | --- |
| E0, E1 | `sonnet/medium` |
| E2, E3, or business logic at any level | `sonnet/high` |
| E3 or business logic, only with `premium-model: fable` | may be `fable/medium` or `fable/high` |

Never write `xhigh` or `max`. The maintainer may edit the line before
approving. The cheaper the executor, the more the plan must say: exact files,
names and expected behaviour, with no decision left to the implementer.

## How to read the issue

- Title and body first.
- Linked issues / referenced PRs.
- Files mentioned by path or symbol — open and skim.
- Existing tests near those files — they tell you the shape of the seam.
- Comments thread — past decisions live there.

## Completion contract

Every plan (E1–E3) ends with the three fields below; E0 carries only
`Verify:`. They define "done" **before** coding, so plan review, code
review and the merge check all judge against the same list.

- **Acceptance** — 2–5 observable outcomes, each checkable as met / not
  met. Outcomes, not tasks ("the footer reads X", not "edit the footer").
- **Out of scope** — what this issue will not change (`none` is valid).
  Anything found outside the scope during implementation is recorded as a
  `[follow-up]` comment on the issue and **not fixed in this PR**.
- **Verify** — exact command(s), runnable from the repo root, each with
  its expected result. When nothing is executable (copy, docs), write
  `manual: <what to look at and what it should show>` — never a filler
  command that proves nothing. A `manual:` check needs a person at
  verification time, so prefer a command whenever one can show the
  outcome. Never empty.

## Plan templates

### E0

```
**Guidance**
<one paragraph>
- Verify: `<command>` → <expected result>
- Exec: sonnet/medium
```

### E1

```
**Plan**
- Change: <one sentence>
- File(s): <paths>
- Acceptance: <2–5 verifiable outcomes>
- Out of scope: <what this issue will not change, or "none">
- Verify: `<command>` → <expected result>
- Exec: <model>/<effort>
```

### E2

```
**Plan**
- Goal: <outcome>
- Files: <paths>
- Approach: <2–4 bullets on the strategy>
- Test plan: <unit + any integration>
- Rollback: <how to undo if it goes wrong>
- Acceptance: <2–5 verifiable outcomes>
- Out of scope: <what this issue will not change, or "none">
- Verify: `<command>` → <expected result> (one line per command)
- Exec: <model>/<effort>
```

### E3

```
**Plan**
- Goal: <outcome>
- Business impact: <who/what is affected, severity, blast radius>
- Files: <paths>
- Approach: <ordered bullets>
- Risks: <bullets>
- Test plan: <unit, integration, manual checks>
- Rollback: <step-by-step>
- Verification post-deploy: <metrics, dashboards, log queries>
- Acceptance: <2–5 verifiable outcomes>
- Out of scope: <what this issue will not change, or "none">
- Verify: `<command>` → <expected result> (one line per command)
- Exec: <model>/<effort>
```

## Decisions to log

When an E2/E3 plan **chooses between real alternatives** whose reason will
matter after the merge (software, data, UX or graphic design), add a short
list right before `Acceptance`; omit it otherwise. Optional for E0/E1.

```
- Decisions to log:
  - <area>: <what is decided> — <what is ruled out and why>
```

Only name them here. `start` publishes the ones that held, at delivery, as
`[decision log]` comments (AGENTS.md → *Decision-breadcrumb convention*). For
a big or structural E2/E3 decision you may suggest a long-form record as
well: append `(record)` to that item. Neither is ever required.

## Second opinion on an E3 plan

Only for E3, and only when `CLAUDE.md` says `adversarial-reviewer: codex`.
After posting the plan and its labels, run **one** round:

```bash
bash .github/scripts/adversarial-review.sh <issue> --plan-round 1
```

It never blocks and is never an approval. Exit `0` / `10` posts
`[plan review r1] <verdict>` on the issue. On any other exit, tell the human
`second opinion not run: <cause>` and finish.

Judge each finding with the repo in hand. While the plan has no approval,
edit your own plan comment in place with what you accept
(`gh api -X PATCH "repos/{owner}/{repo}/issues/comments/<plan-id>"`) and add
`- Second opinion: accepted <IDs>; declined <IDs> — <why>` before
`Acceptance`. Once approved, do not touch it: report the findings instead.
Never run a second round.

## Re-run policy

Before doing any work, **check whether this issue already has an
analyze artifact**:

- A previous comment authored by the bot/agent that looks like an
  analyze post (starts with `**Restatement**:` or contains the
  `**Effort**:` line as a top-level marker).
- An `effort/E0`–`effort/E3` label.
- A `status: ready` label.

A `[split proposal]` is not an analyze artifact for this rule: revising one
(or splitting an issue that grew, signal E) posts a new proposal; the
earlier comments stay.

If **any** of those exists, refuse loud — do **not** re-run silently
just because the user asked again in the same session. Silent re-run
diverges the in-session work from the canonical issue surface, which
is exactly the kind of fail-silent the workflow is designed to avoid.

Stop and reply:

> Issue #N already has an `/analyze` artifact (comment + effort
> label). Silently re-running would diverge what I produce in this
> session from what the issue records.
>
> If you want to redo the analysis, clean the canonical state first:
>
>   1. Delete the previous analyze comment on the issue.
>   2. Remove the `effort/*` and `status: ready` labels, and **re-apply
>      `status: backlog`** — the repo's contract (AGENTS.md → Required
>      labels) is that every open issue carries a status label, so
>      dropping `status: ready` without restoring `status: backlog`
>      leaves the issue without a state:
>      ```bash
>      gh issue edit <issue-number> \
>        --remove-label "status: ready" \
>        --add-label "status: backlog"
>      # Plus any effort/* label the previous analyze applied:
>      gh issue edit <issue-number> --remove-label "effort/E2"  # adjust to actual effort
>      ```
>   3. **If a Project v2 board is configured**, also move the issue back
>      to the `Backlog` column — labels alone won't update the board:
>      ```bash
>      OWNER=$(gh repo view --json owner -q .owner.login)
>      NUMBER=$(grep -E '^PROJECT_NUMBER=' .github/project.env 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '[:space:]')
>      NUMBER=${NUMBER:-$(gh variable get PROJECT_NUMBER 2>/dev/null || echo "")}
>      if [ -n "$NUMBER" ]; then
>        OWNER="$OWNER" NUMBER="$NUMBER" \
>          REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" \
>          ISSUE="<this-issue-number>" STATUS="Backlog" \
>          bash .github/scripts/project-status-set.sh
>      fi
>      ```
>   4. Re-run `/analyze #N`.
>
> If you only want to edit details (e.g. the body of the existing
> plan), edit the comment directly rather than re-running.

The engineer or tech-lead owns the cleanup decision; the skill never
auto-overwrites the previous artifact.

## Overnight lane mode

When the prompt says *Overnight lane run* (issue labelled
`lane/overnight`, runner `.github/scripts/overnight-lane.sh`):

- Post the plan as usual and stop. Do not ask for approval: the runner has
  the plan reviewed and records the approval itself.
- The lane needs an executable `Verify` (commands, never `manual:`) and an
  E0/E1 effort. If the issue cannot meet that, post the honest plan anyway
  (the runner skips it) — never shrink a plan to fit the lane.
- The runner opens the session on the planning profile, and reviews the plan
  itself: skip *Second opinion on an E3 plan*.
- A question you would ask the human becomes
  `[lane] needs the maintainer: <question>` on the issue, and you end.
- **Revision.** When the prompt says the latest plan review requested
  changes, post a **new** plan comment (same template) that resolves each
  Bloqueante of the latest `[plan review rN]` record; adjust the effort
  label if it changed. This is not a re-run: *Re-run policy* does not
  apply, and the earlier plan stays for the record.

## Hard rules

- No branches. No code edits. No PRs. Only an issue comment + label —
  and, after an approved split, the pieces `epic.sh split --apply` creates.
- If the issue is unclear, ask in **Open questions** — do not invent the spec.
- If the change touches anything in ``, the level is E3 — even
  if the diff would be small.
- Never re-run silently when an analyze artifact already exists on
  the issue. See "Re-run policy" above.

## MCP / web-session overrides

Apply this section **instead of** the `gh`/sidecar mechanics in the body
when you are in a web/mobile session without an authenticated `gh`. The
*what* of every step is unchanged — only the *how* differs.

### Tooling contract

- **Resolve tools by capability, not prefix.** The canonical GitHub MCP
  names used here (`get_issue`, `get_issue_comments`, `add_issue_comment`,
  `update_issue`) may be exposed under a server-specific prefix — match by
  name suffix.
- **No GitHub MCP server connected → fail loud.** Stop and tell the human:
  connect the GitHub MCP integration, or run this issue in a desktop
  session where `gh` is available. Never fall back to unauthenticated REST
  calls or to guessing repo state.
- **Field discipline (token efficiency).** Pick the narrowest tool that
  answers the question; cap page sizes on list calls; after each call keep
  only the fields the step needs and drop the rest. Never re-fetch an
  object already read this session. Never quote a full MCP payload into the
  conversation, an issue comment, or any artifact.

### Step overrides

- **Read the issue** with one `get_issue` call (title, body, labels — keep
  those fields only); read the thread with `get_issue_comments` (capped
  page size, author + body only).
- **Post the plan comment** with `add_issue_comment`.
- **Apply labels** with read-modify-write: most servers' `update_issue`
  replaces the full label set, so take the current `labels[].name` you
  already read, compute new set = current − {`status: backlog`} +
  {`status: ready`, `effort/E<n>`}, and write it back with `update_issue`
  (prefer dedicated add/remove-label tools if the server exposes them).
- **Macro check:** list open epics with `list_issues` (label `type/epic`,
  state open, capped page size, paginate). Post a `[split proposal]` with
  `add_issue_comment`. After the approval, do what `epic.sh split --apply`
  does, by hand and in its order: parent label, then each missing piece
  with the issue-create tool (`issue_write` / `create_issue`) — same title,
  labels, milestone and body markers, then the inline plan as a comment —
  then the sub-issue link (`sub_issue_write` / `add_sub_issue`) when the
  server has it, the `[delivery group]` comments and the `[split applied]`
  line. Before creating a piece, search the repo's issues for its
  `<!-- workflow:split #<orig> <Sk> -->` marker and reuse what exists.
  Without a sub-issue tool, skip the link: `epic-status.yml` links each
  piece from its parent marker. Without an issue-create tool, stop and say
  so — never create pieces any other way.
- **Board sync is server-side — never from the session.** Do not invoke
  the sidecar and do not call `gh project`. Applying `status: ready` is the
  whole job: `project-status-labeled.yml` moves the card to Ready, reading
  the number from `.github/project.env`. If the board doesn't move, check
  that workflow's run log — it fails loud there.
- **Second opinion on an E3 plan** — the reviewer CLI does not exist here:
  skip it and say `second opinion not run: no reviewer CLI in this session`.
- **Re-run cleanup** (when an analyze artifact already exists): delete the
  previous comment via the MCP delete-comment tool (or the GitHub UI); swap
  labels back to `status: backlog` with the same read-modify-write. The
  board move-back is automatic — re-applying `status: backlog` triggers the
  labeled workflow. No manual board step, no sidecar.
