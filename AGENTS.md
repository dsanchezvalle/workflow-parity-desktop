<!-- CORE: agnostic -->
# AGENTS.md — Flow & skill specifications

This file defines the issue-driven workflow and the contract each skill must
honor. It is **agnostic**: no stack, framework, or domain assumptions live
here. Project-specific details live in [CLAUDE.md](CLAUDE.md), filled from the
setup `context.yml`.

## End-to-end flow

```
issue (Backlog)
  └─► analyze
        ├─► macro check: one issue, several, or an epic? (see *Macro triage*)
        │     └─► if it splits: `[split proposal]` → human approves once
        │           → `epic.sh split --apply` creates the pieces; each piece
        │             re-enters here (E0/E1 pieces arrive with their plan)
        └─► plan posted on issue, label `effort/E{n}` applied
              └─► human approves on the issue
                    └─► start
                          ├─► move issue to In Progress
                          ├─► create branch <type>/<issue>-<slug>
                          ├─► code-review (mode=plan)
                          ├─► implement
                          ├─► code-review (mode=code)
                          ├─► adversarial review (opt-in; E2/E3, boosted E1; bounded rounds)
                          ├─► verify-sync (if docs or workflows touched)
                          ├─► rebase onto develop
                          └─► push  ──► auto-pr workflow opens PR
                                          └─► project-status moves to In Review
                                                └─► CI green + human approval
                                                      └─► pre-merge freshness check (re-read PR reviews/comments)
                                                            └─► merge to develop
                                                                  ├─► generate-changelog
                                                                  ├─► clean-merged-branch
                                                                  └─► project-status closes issue
                                                                        └─► later: release PR develop → main
                                                                              └─► back-merge main → develop
```

## Flow availability matrix

**Single source of truth for what exists when.** Rows are flow milestones;
columns are the artifacts/surfaces a step might depend on; a cell says whether
that artifact exists *at the end of* that milestone. A step must never assume an
input that the matrix shows as `—` at its row.

| After milestone | issue | state comment | branch | commits | PR | CI | board\* |
|---|:--:|:--:|:--:|:--:|:--:|:--:|:--:|
| analyze (plan posted) | ✓ | — | — | — | — | — | ✓\* |
| start: branch created | ✓ | ✓ | ✓ | — | — | — | ✓\* |
| code-review (plan) | ✓ | ✓ | ✓ | — | **—** | — | ✓\* |
| implement (commits) | ✓ | ✓ | ✓ | ✓ | — | — | ✓\* |
| code-review (code) | ✓ | ✓ | ✓ | ✓ | **—** | — | ✓\* |
| adversarial review (opt-in) | ✓ | ✓ | ✓ | ✓ | **—** | — | ✓\* |
| push → auto-pr | ✓ | ✓ | ✓ | ✓ | **✓** | ✓ | ✓\* |
| merge to develop | ✓ | ✓ (stale: `pushed`) | deleted | ✓ (in develop) | merged | ✓ | ✓\* (done) |

\* **`board` is configuration-conditional.** The Project v2 **card** exists
only when Project v2 is configured (`.github/project.env`, or the legacy
`PROJECT_NUMBER` variable). Read every `board` cell as "✓ **if configured**,
else **labels-only**": with no project number the flow runs labels-only and
**no card exists** — the always-applied `status:*` labels (see *Required
labels*) carry the signal instead. So an instruction must not assume a board
card exists; the issue and its `status:*` label are the unconditional carriers.
This is the first config-conditional column the *Extensibility* note below
anticipates.

The `PR = —` cells on both **code-review** rows are load-bearing: `code-review`
runs pre-push (start steps 3 and 5), so the PR does not exist yet — it is born
at the push (start step 8). A rule that demands a `[decision]` breadcrumb *on
the PR* during `code-review` is unsatisfiable by construction; the breadcrumb is
required only on surfaces that exist at review time (always the issue; the PR
once `auto-pr` opens it). This failure mode is prevented by reading the matrix.

**Derived rule.** No instruction may assume an artifact its step does not
guarantee — check this matrix before requiring an input. Preconditions in the
skill specs below are validated against it.

**Pre-merge freshness.** A precondition of the **merge** row: before
merging, re-read the PR's current state — its reviews, comments, and check
rollup. They exist (PR opened at push) and **may have changed since the last
`code-review`**: an asynchronous reviewer (an external bot such as Codex, or a
colleague) can land a comment *after* the decision to approve but *before* the
merge lands, and that window is invisible to anyone who merges on a stale read.
Reviewer-agnostic and cheap — two read calls:

```bash
gh pr view <N> --json reviews,comments,statusCheckRollup   # review summaries, issue comments, checks
gh api repos/<owner>/<repo>/pulls/<N>/comments             # inline review-thread comments
# MCP equivalent: get_pull_request_reviews + get_pull_request_comments + get_pull_request_status
```

Both reads are required: `gh pr view` returns issue-level comments and each
review's *summary* body, but **not** the inline comments attached to specific
lines — those live only in the review-comments API (`pulls/<N>/comments`). An
async bot like Codex posts its findings as inline review comments, so omitting
that second call re-reads the PR yet still misses exactly the late feedback this
check exists to catch.

If anything landed since the last review, **evaluate it before merging** — judge
it like any other review comment (see `code-review` → *External reviewer bot*);
do not merge blind. If it warrants a trajectory change, leave a `[decision]`
breadcrumb (see *Decision-breadcrumb convention*) and address it in a new commit
rather than merging over it. This precondition is owned by whoever performs the
merge; `start` restates it at its close (the *Pre-merge freshness check* in its
*Post-push* section).

**Trajectory decisions change what exists.** The flow is near-linear, but the
*decisions* taken along it (a mid-implementation pivot, a re-scope, a
`resume` into a fresh session) determine which step comes next and therefore
which inputs are present. Consult the matrix for the **actual** next step, not
the nominal one — a resumed issue at `status: ready` may carry only a branch and
no commits, for example.

**Extensibility (door left open).** Today the matrix models one path. It extends
to alternative routes without rewrite: add rows, or make a cell's availability
conditional on the route taken — the `board\*` column already does exactly this
(conditional on Project v2 configuration). Multi-route modelling is out of scope
now but the shape (rows = milestones, columns = surfaces, cell = exists-or-not,
optionally conditional) does not preclude it.

**Modality note.** This matrix is the **github-driven** flow. The `local`
modality produces no GitHub PR or CI surfaces — its trajectory decisions and
breadcrumbs live in the workspace JSON, not on a PR (see
[local/README.md](../../local/README.md) → *End-to-end flow* / *Decision
breadcrumbs*). The temporal axis (*what exists when*) modelled here is distinct
from the cross-pack axis (*what file lives in which modality*) tracked
separately; both touch this file but do not share cells.

**Maintenance note.** When you add or reorder a step, or change what a step
produces, **revalidate this matrix in the same change**. It is the single
source: skill specs reference it ("see AGENTS.md → Flow availability matrix"),
they do not restate it.

## Skill specs

All skills are project-agnostic by definition. Project-specific behavior is
parameterized via `CLAUDE.md` placeholders or read at runtime from the repo.

### analyze

Inputs: issue number or URL.
Outputs: a comment on the issue containing
  1. one-line restatement of the request,
  2. effort classification (E0–E3) with the reason,
  3. a plan sized to the effort, ending in the completion contract
     (`Acceptance` / `Out of scope` / `Verify`; E0: `Verify` only) and an
     `Exec: <model>/<effort>` line,
  4. open questions for the human, if any.
Side-effects: applies `effort/E{n}` label. On an opted-in repo, an E3 plan
also gets one non-blocking `[plan review r1]` from the reviewer.
Constraints: must not create a branch, must not write code.
Macro check: before sizing, decides whether the request is one issue,
several independent issues or an epic (see *Macro triage*). When it
splits, the output is a `[split proposal]` instead of a plan, and no
`effort/*` label is applied to the issue being split.

### start

Inputs: issue number, link to the approved plan comment.
Preconditions:
  - the issue has an approved plan comment (a dedicated maintainer comment
    whose point is the approval — `approved`; a comment that merely contains
    the word, or a workflow record, never counts),
  - an E2/E3 plan carries the completion contract,
  - the issue is not an epic (`type/epic`): epics are never started, their
    children are,
  - working tree is clean,
  - default branch is `develop`.
Steps:
  1. Move issue to In Progress.
  2. Create branch from `develop`: `<type>/<issue>-<slug>`. For a
     delivery group, `<issue>` is the group's first member (see *Macro
     triage*).
  3. Run `code-review` in `plan` mode against the approved plan.
  4. Implement through the `implementer` subagent on the plan's `Exec`
     profile, committing logically (Conventional Commits); out-of-scope
     findings become `[follow-up]` comments, not commits.
  5. Run the plan's `Verify` commands, then `code-review` in `code` mode
     (at most 2 `REQUEST CHANGES`).
  5b. Opt-in (`adversarial-reviewer: codex` in `CLAUDE.md`), for E2, E3 and
     keyword-boosted E1: the bounded adversarial review — default 2 rounds
     (`adversarial-rounds: <n>`, 1–3, only in the approved plan), each
     verdict recorded on the issue, a stop for the maintainer only on a
     stop category (`status: blocked`, no push). Never blocked by tooling:
     reviewer CLI here → else the reviewer on the PR (fresh on the head
     SHA) → else go on, recording «adversarial review not run: <cause>».
  6. Run `verify-sync` if docs or workflows changed.
  7. Rebase onto `origin/develop` (`Verify` again if the SHA changed and
     5b ran).
  8. Push — through the push gate when 5b ran. The `auto-pr` workflow
     opens the PR.
Postconditions: PR exists, linked to issue, CI running.

### code-review

Two modes. Hard split — the mode is required. Both run pre-push, so the PR does
not exist yet (see *Flow availability matrix*): never require an artifact the
matrix marks `—` at the code-review rows.

**Mode `plan`** — runs before any code is written.
Checks:
  - architectural fit with existing code,
  - anti-overengineering (no speculative abstractions, no premature generalization),
  - scope discipline (does the plan match the issue?),
  - missing test or rollback considerations,
  - completion contract present (E0: `Verify` only), `Verify` executable or
    an explicit `manual:` check.
Output: APPROVE / REQUEST CHANGES, with line items.

**Mode `code`** — runs after implementation, before push.
Checks:
  - implementation matches the approved plan,
  - security (input validation at boundaries, secrets, authz),
  - performance (no obvious N+1, unbounded loops, sync I/O in hot paths),
  - Conventional Commit messages,
  - tests cover the change (unit at minimum; integration if I/O involved),
  - each `Acceptance` item has evidence; out-of-scope changes leave the diff.
Output: APPROVE / REQUEST CHANGES, with line items.

An optional **external reviewer bot** (e.g. Codex commenting on the PR,
automatically or via `@codex review`) is treated as an **independent
reviewer**, never an auto-apply queue: judge each comment with full context,
never auto-apply, and decline any — with a reason — when a design decision
forbids it or it is not pertinent. The pack neither installs nor requires it
(reviewer-agnostic). See `code-review` → *External reviewer bot*.

### review-pack

Inputs: PR number (required), linked issue number (optional).
Outputs: a neutral REVIEW CONTEXT PACKET (issue/PR intent, acceptance
criteria, scope, decisions, changed files, checks, risks) formatted for
handoff to an external reviewer. Read-only — never modifies files, posts
comments, or pushes.
Tooling: capability-detected — GitHub MCP (web/mobile) or `gh` (desktop).
Use: an optional external review pass the engineer runs; the pack's own
reviewer is `code-review`, and the pack stays reviewer-agnostic.


### resume

Inputs: issue number or URL.
Outputs: a chat report — status, branch/PR/CI, current agreement (plan +
`[decision]` breadcrumbs), reviews, pending `[follow-up]`s, mismatches, and the
next step.
Reads: the issue, its current state comment (see *State comment convention*),
the comment timeline, the remote branch, the PR.
Constraints: read-only — never comments, relabels, pushes, fetches, or checks
out. The surfaces win over the state comment; disagreements are reported. An
interrupted `start` (in-progress label, no remote branch, no PR) is reported
as such, never answered with a bare `/start`. An adversarial-review loop or a
stop (`status: blocked`) is reported with the recovery that applies; the
writes that recovery needs are made by the session that continues `start`,
not by `resume`.

### deploy-pipeline

Stack-dependent. Filled from the template during setup.
Default checklist: build, lint, typecheck, env vars present, migrations
runnable & reversible, rollback plan documented.

### changelog-reporter

Trigger: push to `develop` (skips its own `chore(changelog): update` commits
by subject — not `[skip ci]`, which would poison the release boundary).
Behavior: appends a date-grouped entry to `CHANGELOG.md` derived from the
merged commits since the last entry. **No version numbers.** Format:

```
## YYYY-MM-DD
- <type>: <subject> (#<issue>)
- decision(<area>): <text> (#<PR>)
```

The `decision(…)` lines come from `[decision log]` comments on merged PRs and
the issues they close (see *Decision-breadcrumb convention*).

### verify-sync

Bidirectional structural check between `CLAUDE.md` / `AGENTS.md` and
`.github/workflows/`. Examples:
  - every skill listed in CLAUDE.md exists at the referenced path,
  - every workflow file is referenced or explicitly listed in CLAUDE.md,
  - the branching model in CLAUDE.md matches workflow triggers.
Output: PASS / FAIL with diffable details.

## Repository workflows

The setup installs these GitHub Actions workflows under
`.github/workflows/`. The skill-driven flow above depends on them; they
are listed here by filename so `check-docs-sync` can verify each is
documented (the check greps `AGENTS.md` for every `*.yml` basename).

- `ci` — runs the project's lint, typecheck, and test commands on every
  PR to `develop` and on push to `develop` / `main`.
- `auto-pr` — opens a PR to `develop` when a feature branch is pushed,
  linking it to the originating issue via `Closes #N` (one line per member
  when the issue leads a delivery group).
- `project-status` — fires on PR open / merge events and updates the
  `status:*` label and Project v2 Status field of the branch issue and of
  every delivery-group member the PR closes, then syncs their parent epic
  (`.github/scripts/epic.sh sync`).
- `project-status-labeled` — server-side Project v2 board sync. Listens to
  `issues: labeled` and PR open/merge events and moves the board card to the
  matching column, reading the number from `.github/project.env` (falling
  back to the legacy `PROJECT_NUMBER` variable). Keeps the board in sync for
  web/mobile sessions with no session-side sidecar, and is idempotent with
  the `project-status-set.sh` sidecar the desktop skills call.
- `issue-status-default` — applies `status: backlog` to newly opened
  issues so every issue starts from a known state (an issue opened with a
  `status:*` label already has one and is left alone).
- `epic-status` — keeps an epic in line with its children on issue
  opened / closed / reopened / `status: in progress` events: links a child
  that only carries the parent marker, moves the epic to in progress, closes
  it with its last child, reopens it when a child reopens
  (`.github/scripts/epic.sh sync`).
- `generate-changelog` — appends a date-grouped entry to `CHANGELOG.md`
  on push to `develop`, including `[decision log]` comments
  (`.github/scripts/changelog-decisions.sh`).
- `clean-merged-branch` — deletes the feature branch after squash-merge.
- `back-merge` — opens a back-merge PR from `main` into `develop` after
  a release so `develop` never falls behind.
- `check-docs-sync` — CI-time enforcement of the `verify-sync` skill:
  every skill in `CLAUDE.md` resolves, every workflow file appears in
  `AGENTS.md`, and any workflow change is co-changed with `CLAUDE.md`
  or `AGENTS.md`.
- `validate-release-pr` — gates PRs from `develop` to `main` (release
  shape: Conventional Commit title, no merge commits, base is `main`).
- `no-agent-attribution` — fails a PR only when an AI agent would become a
  co-author: a Claude or Codex `Co-authored-by` (commit message or PR body)
  or a commit whose author/committer is `noreply@anthropic.com` /
  `noreply@openai.com`. Human co-authors always pass. Other agent marks
  (`Claude-Session:`, "Generated with Claude Code / Codex", Codex task
  links) only raise a warning. CI-side backstop for
  the anti-leak rule in `start` and the `attribution` block in
  `.claude/settings.json`.

## Agent attribution that slipped through

Prevention comes first (the `attribution` block, Codex's
`commit_attribution = ""`, the `no-agent-attribution` check). When a mark
gets through anyway:

- **Open PR, not merged yet.** Fix that feature branch only: amend or
  `git rebase -i` to reword the commits (and re-commit any whose author or
  committer is an agent under your own name), then
  `git push --force-with-lease` on that branch. Edit the PR title/body by
  hand. Shared history is untouched.
- **Already on `develop` / `main`.** Default: leave it. Rewriting shared
  history is worth it only for a young repo with no tags/releases and few
  clones. Then use workflow-template's `scripts/strip-agent-attribution.sh`
  (dry run by default, `--apply` to rewrite) on a fresh clone, since it
  refuses local branches that differ from `origin`: every branch at once, backup
  bundle first; it removes agent trailers, `Claude-Session:`, "Generated
  with…" footers and Codex task links **and** remaps agent author/committer
  identities to yours, keeps human co-authors, and prints the
  `--force-with-lease` push commands instead of pushing. Afterwards confirm
  that no agent is listed with `gh api repos/<owner>/<repo>/contributors`.
- **Warnings only** (`Claude-Session:`, "Generated with…", Codex task
  links): edit the PR body; with squash merges set to *Pull request title
  and description*, commit-message marks never reach `develop`.
- Rewriting messages alone is not enough: a commit authored as
  `noreply@anthropic.com` / `noreply@openai.com` still lists the agent as a
  contributor.
- Old PRs keep their original commits in `refs/pull/*/head`; GitHub does not
  let you rewrite them, only GitHub Support can purge them.

## Escalation rules

- Any change touching authentication, billing, data migration, public API
  shape, or paths listed under `` in CLAUDE.md → E3.
- A plan rejected by `code-review (plan)` → `start` stops at once; the
  human revises or re-approves the plan.
- `code-review (code)`: at most 2 `REQUEST CHANGES`; after the 2nd, the
  open findings follow `start` → *After the last round*.
- Adversarial review: never more rounds than the limit recorded at loop
  start. Only a stop category (resources, money, the project's foundational
  principles, leaving the plan into data / sources / publication / auth /
  schema, destructive actions outside the allow list) stops for the
  maintainer: `[escalation: finding]` + `status: blocked`, no push. A
  reviewer that is missing or fails is never a stop: the review falls back
  to the PR, or is recorded as not run (`start` → *Layers*). Clearing a stop posts
  `[escalation resolved]` (same cycle, round and SHA) before the state and
  label change, so the cleared escalation stays historical.
- Any failed `verify-sync` → block push; do not proceed.

## Overnight lane (opt-in)

`.github/scripts/overnight-lane.sh` runs on the maintainer's machine, on a
schedule the maintainer sets up. It takes open issues labelled
`lane/overnight` that are small (E0/E1, type
`fix|docs|test|chore|refactor`, no keyword booster or E3 domain, an
executable `Verify`). For each one it runs fresh agent sessions in
*Overnight lane mode* (see `analyze` and `start`) under
`.claude/lane-settings.json`, which adds denies only.

- **Plan approval:** on a labelled issue, the runner reviews the latest
  plan (`adversarial-review.sh --plan-round`) and, on APPROVE with no
  stop tag, posts `[lane approval] plan <id> @ <version>`. That record
  counts as the approval of that plan only, and only while the label is on
  the issue. Editing the plan voids it: the edited plan is reviewed again. The
  agent never posts it. A plain `approved` comment does not skip that
  review in the lane. Outside the lane the dedicated `approved` comment
  stays the only approval.
- **Merge:** the runner (never the agent) squash-merges into `develop`,
  pinned to the PR head. It does so only when `Verify` passes on that head,
  CI is green, the last `[adversarial review rN]` is APPROVE on that head
  with no `[stop:` tag, no PR feedback is newer than it (the pre-merge
  freshness check), there is no active escalation and the review ran,
  the diff stays within the size caps, and no changed path matches an E3
  domain or booster keyword. Otherwise the PR stays open, and the reason
  goes in the issue's `[lane] <outcome> — <reason>` comment.
- **Ledger:** the agent posts with the maintainer's account, so the runner
  trusts a `[lane approval]`, `[plan review rN]` or `[adversarial review rN]`
  only if its id is in its local ledger and the comment was never edited (written by the runner and `adversarial-review.sh`,
  never by the agent). A review done on the PR (layer 2) leaves the PR open.
- Never `main`, never a release. Each merge is one squash, so it can be reverted.

## Model and effort per phase

A strong model plans; a cheaper one executes a detailed plan.

| Phase | Default | E2, E3 or business logic |
| --- | --- | --- |
| Planning (`analyze`) | `opus` / `medium` | `opus` / `high` |
| Execution (`implementer` subagent) | `sonnet` / `medium` | `sonnet` / `high` |
| Reviews (`code-review`, plan and code) | session model / `high` | same |

Effort levels: `low < medium < high < xhigh < max`. The workflow never picks
`xhigh` or `max` on its own. *Business logic* means a rule the business
depends on: prices, calculations, permissions, states and their transitions.

- **The plan decides.** Its last line, `Exec: <model>/<effort>`, sets the
  execution profile. The maintainer may edit it before approving. Missing or
  invalid → the default of the table for the issue's effort.
- **Escalation.** Two Verify or CI failures on a profile move the next fix
  one step up, `sonnet/medium` → `sonnet/high` → `opus/high`, and never
  further (`start` → *Implementation and escalation*).
- **Fable is opt-in.** `premium-model: off` in `CLAUDE.md` (the default, also
  when the line is absent) keeps it out of planning and execution. Only the
  maintainer sets it to `fable`. Escalation never uses it.
- **Overnight lane.** The runner opens `analyze` sessions on `opus/medium`
  and `start` sessions on the approved plan's `Exec`.
- **What overrides this.** `CLAUDE_CODE_EFFORT_LEVEL` in the environment wins
  over every effort set here: leave it unset. So does
  `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` over the subagent's model. Claude Code
  before v2.1.292 cannot set a subagent's effort per launch: the implementer
  then stays on `medium`, whatever `Exec` says.

## Required labels

The setup script creates this exact set via `gh label create`. Skills and
workflows assert these names verbatim — a typo means the workflow fails
loudly so the readiness check catches it.

**Effort** (applied by `analyze`):

- `effort/E0`, `effort/E1`, `effort/E2`, `effort/E3`

**Status** (applied by `analyze` / `start` / `project-status.yml`):

- `status: backlog` — `issue-status-default.yml` applies on issue
  opened. Default state for newly opened issues, no human action needed.
- `status: ready` — `analyze` applies after posting the plan, awaiting
  human approval (replaces `status: backlog`).
- `status: in progress` — `start` applies on branch creation.
- `status: in review` — `project-status.yml` applies on PR open.
- `status: done` — `project-status.yml` applies on PR merged.
- `status: blocked` — `start` applies it **alongside** `status: in progress`
  when the adversarial review stops for the maintainer (escalation). The
  board keeps the card in *In Progress*; the stop's recovery removes the
  label (see `start` → *Adversarial review*).

**Lane** (opt-in, applied by the maintainer only):

- `lane/overnight` — the issue may go through the overnight lane (see
  *Overnight lane*). Removing it withdraws the issue and its lane approval.

**Type** (applied by humans on issue creation; `start` reads it to pick the
branch prefix):

- `type/feat`, `type/fix`, `type/docs`, `type/refactor`, `type/chore`, `type/test`

**Epic** (applied by `epic.sh split --apply` from an approved split):

- `type/epic` — the parent issue of an epic. It carries no `effort/*`
  label and is never started; `epic-status.yml` moves it with its children.

Notes:

- Project v2 board (opt-in): if `vars.PROJECT_NUMBER` is set, the board
  carries the primary signal; the `status:*` labels remain as a secondary
  signal so label-only consumers stay correct.
- All label mutations in `project-status.yml` run **without** `|| true` —
  if a label is missing or misnamed, the workflow fails. Do not silence it.

## Decision-breadcrumb convention

The issue carries the original intent (analyze plan, status labels).
The PR, **once it exists**, carries the diff and its review comments. Any
**decision that changes the trajectory after the plan was approved** must
leave a concise breadcrumb so a future reader can reconstruct *why* the
implementation ended where it did without opening the chat.

**Trigger events** (any of) — a trajectory-changing decision is:

- A pre-push `code-review` (plan or code mode) iteration that returned
  `REQUEST CHANGES` and was acted on.
- A technical pivot mid-implementation (chosen approach abandoned for
  a different one).
- A business or technical clarification — **including one surfaced during
  PR review** (by the engineer, the tech-lead, or an external reviewer such
  as Codex) — that changes acceptance criteria. Example: a requirement stated
  in the issue is found, on review, to be unnecessary after a technical or
  business change and is dropped; that decision steers every adjustment made
  after it.
- A scope adjustment (item dropped, item added) relative to the
  approved plan.

**Where to post — every surface that exists when the decision is taken.**
The required surfaces follow the *Flow availability matrix*, not a fixed
"both": the **issue always exists**; the **PR exists only once `auto-pr`
opens it** (`start` step 8). Never demand a breadcrumb on a surface the
matrix marks `—` at that point. Two cases:

- **Pre-push decision** — taken during `analyze`, `start`, or a pre-push
  `code-review` plan/code pass, when the PR does not exist yet. Post the
  breadcrumb on the **issue** (the canonical record). When `auto-pr` later
  opens the PR, `start` **mirrors** the same `[decision]` text onto the PR so
  a PR-only reader sees it — mirrored once the PR exists, never demanded
  before.
- **PR-review decision** — taken after the PR is open, during review by the
  engineer / tech-lead / external reviewer, or in any later session. Both the
  issue and the PR exist, so post the same text on **both**. This is the
  bucket the "both surfaces" expectation was always about — note that the
  pre-push `code-review` *skill* is a distinct step from this post-open PR
  review; do not conflate them.

**Format** — one or two lines, same text on each surface it is posted to:

```
[decision] <what changed> — <why>.
```

Example:

```
[decision] Switched from in-process queue to Redis Streams — review
flagged that the in-process queue loses messages on pod restart.
```

**Scope added** — a decision that adds work carries the contract for it
(see *Follow-up convention*), one line each:

```
[decision] <what was added> — <why>.
Acceptance: <added outcome(s)>
Verify: `<command>` → <expected result>   (or manual: <check>)
```

The executing skill (`start`, `code-review`) posts the comment on the
surface(s) that exist when it detects a trigger event. The engineer may
append a follow-up comment with deeper rationale when the one-liner is
insufficient.

These breadcrumbs are **consumed**, not write-only: `code-review` honors them
on re-review via its *Comment precedence (anti-anchoring)* rule — a later
`[decision]` recording an accepted scope change is respected, not re-flagged
as a plan deviation on the next pass.

**Lasting decisions — `[decision log]`.** A `[decision]` explains a change
of course and stays in the thread. A decision worth finding later (what was
chosen, what was ruled out and why) gets its own one-line comment, which
`generate-changelog` publishes in `CHANGELOG.md`:

```
[decision log] <area>: <what was decided> — <what was ruled out and why>.
```

Example:

```
[decision log] checkout screen: one-page form — 3-step wizard ruled out, users dropped at step 2.
```

Keep it on one line: only the first line of the comment is published.

- `area` is free text: a module, a screen, "design system", "data"… It
  covers software and UI / graphic design alike.
- Post it on the issue **or** the PR, as a normal comment by a maintainer
  (or an agent using their account). One surface is enough, no mirroring.
  Comments by anyone else are not published.
- It is a publication record: it does **not** amend the agreement and does
  **not** close a review finding. If a lasting decision also changes the
  approved plan, post both comments.
- `start` posts the ones the plan listed under `Decisions to log` at
  delivery, once the PR exists, with the final wording. Anyone may add one
  later: it is published while its PR is among the last 30 merged.
- A big or structural decision may also get a long-form record (template:
  `.claude/skills/start/decision-record.md`); link it from the line. Nothing
  checks for a log entry or a record, and nothing blocks without them.

## Follow-up convention

The plan's **completion contract** (`Acceptance` / `Out of scope` /
`Verify`, see `analyze` → *Completion contract*) fixes what "done" means
before coding. Work discovered **outside** that scope during
implementation or review — a nearby bug, a refactor, a missing test for
untouched code — is **not fixed in this PR**. Record it on the issue:

```
[follow-up] <what> — <where / why it matters>.
```

One comment per item, posted by the skill that finds it (`start`,
`code-review`). The agent only **lists** follow-ups; opening an issue for
one is the engineer's call (`gh issue create` stays off the allowlist).
The one exception is a piece of an approved split: `epic.sh split --apply`
creates exactly the pieces of the approved `[split proposal]`, nothing else
(see *Macro triage*). A follow-up the agent thinks should become a piece is
marked `[follow-up] split: <what> — <why>` and goes into the next split
proposal only if the engineer asks for one.
Scope grows only when the engineer accepts it in the thread — then it is a
scope adjustment and takes a `[decision]` breadcrumb, not a `[follow-up]`,
and that breadcrumb **extends the contract** in the *Scope added* format
(see *Decision-breadcrumb convention*), so the added work is judged like
the rest.

## Macro triage

`analyze` sizes **one** issue. Before it does, it asks a cheaper question:
is this one issue, several independent issues, or an epic? When nothing
signals a split, it goes on exactly as before — a lone E0 costs nothing
more. GitHub-native parts only: sub-issues, "blocked by" dependencies,
milestones and one label (`type/epic`; issue types exist only for
organizations).

**Signals** (any one opens the check):

- **A — several asks.** The issue holds two or more requests that could each
  ship and be reverted on its own (a list of notes, "and also…").
- **B — mixed risk.** Pieces fall in different `` entries, or
  an E3 piece comes with non-E3 parts that can be separated.
- **C — an open epic fits.** List **all** open `type/epic` issues
  (paginated). One fits when it shares the piece's area and its outcome
  names what the issue asks. This is a suggestion inside the proposal,
  never a conclusion.
- **D — growth during `start`.** Before proposing a *Scope added*, `start`
  checks whether the addition is in another area or would raise the effort
  level. If so it recommends a split instead: a `[follow-up] split: …`. The
  approved plan does not change and the work done stays. If the engineer
  accepts the scope anyway, the *Scope added* rule applies as before.
- **E — asked.** "split #N" on an issue that grew.

**Decision rules, in order:**

1. **Hard limits.** An E3 piece ships alone: no shared issue, no shared PR.
   Different E3 domains never mix.
2. **Dependencies.** If B needs A, B waits on A (`After: S1` → a native
   "blocked by"). B never rides in A's PR when A is E3.
3. **One issue** — one outcome, one area, one risk level: today's flow.
4. **Several independent issues** — each piece ships and reverts alone and
   they share no outcome. A batch (a round of feedback) takes an optional
   **milestone**, never a parent.
5. **Epic** — the pieces share an outcome that fits one checkable sentence
   ("when all of this ships, X is true") **and** there are 3+ pieces, or 2
   with one E2+. A parent issue with sub-issues.

**Area** = the top-level directory of the files a piece touches; when
`CLAUDE.md` declares *Hot paths*, the first matching entry.

**Delivery groups.** Up to 3 E0/E1 pieces of the same area, no keyword
booster, may share one branch and PR. E2 ships alone; E3 always ships alone.
The group's first member is the **primary**: the branch is named after it
and it carries `[delivery group] #<primary> #<b> #<c>`. `auto-pr` writes a
`Closes` line per member, and `project-status` moves and closes exactly the
members that are both in that comment and in the PR body — any other
number is ignored. The group runs on the highest `Exec` of its members: model
first (`sonnet` < `opus` < `fable`), then effort. Groups do not run in the
overnight lane, which stays one issue per PR.

**The proposal** — one comment, replacing the plan:

```
[split proposal]
Kind: <epic | several>
Outcome: <one checkable sentence>          (epic only)
Milestone: <name | none>

### S1 — <title>                            (or `### S1 — #57` to reuse an issue)
- Effort: E1 · Type: fix · Area: <area> · Group: <A | none> · After: <S2 | none>
- Plan:
  - Change: …
  - Acceptance: …
  - Out of scope: …
  - Verify: `<command>` → <expected result>
  - Exec: <model>/<effort>

### S2 — <title>
- Effort: E3 · Type: feat · Area: <area> · Group: none · After: none
- Plan: none
```

E0/E1 pieces carry their plan inline (E0: guidance plus `Verify`; E1: the
E1 template), ending in the `Exec` line. E2/E3 pieces carry `Plan: none`: they get their own `analyze`
and their own approval. Piece ids (`S1`…) stay stable across revisions.

**Approval — once.** The maintainer posts one dedicated `approved` (same
rule as a plan), and may first ask to drop or move pieces; the agent then
posts the revised proposal and the approval counts only when it is newer
than the proposal's last edit. Then `bash .github/scripts/epic.sh split <N>`
shows what will happen and `--apply` does it:

- **an issue that has already started** (in progress, in review, or with a
  state comment) must be listed as one of the pieces (`### Sk — #<N>`);
  otherwise `--apply` refuses. Work already begun is never left out;
- **epic:** the issue becomes the parent (`type/epic`, its `effort/*`
  removed) and cannot also be a piece. If it has already started, a new
  parent is created instead and the issue becomes one of its children;
- **several:** the pieces are created and the original issue is closed as
  *not planned* with `[split applied] …` (an issue already started stays
  open as one of the pieces);
- each piece gets `type/*`, the milestone, its sub-issue link and its
  "blocked by" links, plus the body markers
  `<!-- workflow:split #<orig> <Sk> -->` and `<!-- workflow:parent #<P> -->`;
- E0/E1 pieces open as `status: ready` with `effort/E<n>` and their plan
  posted in the `analyze` format. `start` accepts the split approval for
  them (`epic.sh approval <N>` prints `approved …`): no second approval.
  That holds only while the approved proposal is the one applied and the
  piece's plan is the plan it approved; a revision that changes a piece's
  plan under the same id leaves that piece needing its own `approved`.
  E2/E3 pieces open as `status: backlog`;
- each group's primary gets its `[delivery group]` comment.

Re-running `--apply` creates nothing twice (the markers are the key), and
the script creates **only** the pieces of the latest approved proposal: `gh
api` is allowed, so the approval check lives in the script.

**Epic lifecycle** (`epic.sh sync`, from `epic-status.yml` and
`project-status.yml`):

- the first child that starts → epic `status: in progress`;
- the last child closed → `[epic] all children done — …` (children closed
  as not planned are listed), epic closed as done;
- a child reopened after that → the epic reopens, in progress. An epic
  closed by hand stays closed: `sync` reopens only an epic whose current
  close came right after its own latest `[epic] all children done` record,
  with no reopen in between.

The changelog is unchanged: one squash per PR, a grouped PR is one line, and
`[decision log]` comments are harvested from every issue a PR closes. An
epic may span releases; nothing waits for it.

**Without `gh` (web/mobile).** The session needs only to create issues and
comment (`issue_write`/`create_issue`, `add_issue_comment`). Without a
sub-issue tool, a piece still carries the parent marker and `epic-status.yml`
links it on `issues: opened`. If the server cannot create issues, the
session stops and says so. Never fall back to unauthenticated calls.

## State comment convention

`start` keeps **one current** state comment per issue so any session
(desktop, web, mobile) can pick the issue up without the chat. It is written
at `start` step 1, at each phase boundary and on every stop (see `start` →
*State comment*). Its first line is a versioned marker; the field set is
closed:

```
<!-- workflow:state v2 -->
**Workflow state**
- phase: <in-progress | plan-review | implementing | code-review | adversarial-review | pushed | blocked>
- last step: <start step N — name>
- branch: <name or —>
- pr: <#N or —>
- reviews: plan <APPROVE | REQUEST CHANGES | —> r<n>; code <… | —> r<n>
- loop: <— | cycle <k>; max <n>; round <r>; step <review|triage|fix|verify|pr|closed>; reviewed <sha>; head <sha>; verify <pass|fail|—> @ <sha>>
- reviewer: <— | local | pr: <why not here> | not run: <cause>>
- review report: <— | accepted <n>, declined <n>, deferred <n>, resolved by implementer <n>>
- escalation: <none | finding c<k> r<r> @ <sha> comment <id>>
- blockers: <one line or none>
- next step: <one line>
- follow-ups: <count of [follow-up] comments, or none>
- updated: <ISO-8601 timestamp>
```

`reviews` carries each mode's last verdict and its round (`r1`, `r2`…;
`—` with no round when that mode has not run).
`last step` records what already finished; work continues from `next step`,
never by repeating `last step`.

- **Current state** = the **most recently created** issue comment whose
  body starts with a supported marker. One rule for every writer and
  reader:
  - CLI (`gh`): `start` edits the current state comment in place — an issue
    driven only from the CLI carries exactly one.
  - A surface that cannot edit comments (an MCP server without a
    comment-edit tool) posts a **new snapshot** at each boundary instead;
    the thread keeps the history. A later CLI session edits the most recent
    snapshot, so a mixed history stays consistent.
  - `v1` (no loop fields) and `v2` are both read; `start` writes `v2` and
    rewrites a `v1` body on its next write. An unknown version (`v3`…) is
    ignored and reported.
- `start` owns it and stops updating it after the push; the merge is read
  from the PR (a merged issue's state comment still says `pushed`).
- It is a **summary, never the source of truth**: labels, branch and PR win
  when they disagree, and `[decision]` / `[follow-up]` stay separate comments
  (editing the state comment loses its own history, not theirs).
- Changing a field or its meaning bumps the marker version.

## Invariants

- `start` never runs without an approved plan comment (in the overnight
  lane: a `[lane approval]` that names the latest plan).
- Only the overnight lane's runner merges without a human, and only into
  `develop` when every merge check passes (see *Overnight lane*).
- `code-review (plan)` never runs without a plan in the issue.
- A skill never edits another skill's output.
- The setup conversation (`/workflow-setup`) is the only entry point that
  writes to `.workflow-staging/`.
- Any trigger event listed under **Decision-breadcrumb convention**
  must leave a matching breadcrumb on every surface that exists when the
  decision is taken — always the issue; the PR once `auto-pr` opens it
  (per the **Flow availability matrix**), never demanded before.
- Once `start` has begun, the issue carries a state comment (see **State
  comment convention**); it never overrides labels, branch or PR.
- An out-of-scope finding becomes a `[follow-up]` on the issue, never a
  fix in the same PR (see **Follow-up convention**).
- Issues are created by the agent only as the pieces of an approved
  `[split proposal]` (see **Macro triage**). An E3 piece never shares an
  issue or a PR; a PR closes only the members of its delivery group.
- When the adversarial review ran, the branch is pushed only through the
  push gate: loop closed, closure recorded, no active escalation, and
  `Verify` passed on the exact SHA being pushed (a review handed to the PR,
  or recorded as not run, needs no local closure — `Verify` and no active
  escalation still hold). A review not run is never merged past silently:
  the human sees «adversarial review not run: <cause>» first.
- A `[review response]` is an argument, never a decision; adversarial-review
  records use neutral markers and never name a tool or an agent.
- No instruction assumes an artifact its step does not guarantee —
  validated against the **Flow availability matrix** (the single source for
  *what exists when*).
- A PR is never merged on a stale read: its reviews/comments/checks are
  re-read immediately before the merge (see **Pre-merge freshness**), so an
  asynchronous review landing between approval and merge is evaluated, not
  missed.
