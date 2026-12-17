<!-- ADAPTER: claude -->
# workflow-parity-desktop — Operating Guide

This file is the entry point for Claude Code in this repository. Keep it short
and current; deep detail belongs in the linked skills and in
[AGENTS.md](AGENTS.md).

## What this project is

- **Domain:** A minimal static marketing site (a homepage plus an about page) used as
a throwaway fixture for the workflow-template twin-repo parity test
(issue dsanchezvalle/workflow-template#67). The site is intentionally
tiny so issues exercise the workflow, not the implementation.
- **Stack:** Node 20 + static site (HTML/CSS/JS)
- **Code language:** en
- **UI / user-facing language:** en
- **Hosting / runtime:** 
- **Data layer:** 

## Workflow at a glance

Issue → `analyze` → human-approved plan → `start` → `code-review (plan)` →
implement → `code-review (code)` → `verify-sync` → push → PR → merge to
`develop` → release PR to `main`.

When a request holds several deliverables, `analyze` proposes a split
first — several issues, or an epic (parent + sub-issues) — approved once;
small pieces of one area may share a PR, E3 pieces never do (AGENTS.md →
*Macro triage*).

Branching:

- `main` — production. Protected. Only release PRs from `develop` land here.
- `develop` — integration. Default branch. PRs from feature branches land here.
- Feature branches: `feat/<issue>-slug`, `fix/<issue>-slug`, `docs/<issue>-slug`,
  `refactor/<issue>-slug`, `chore/<issue>-slug`, `test/<issue>-slug`.

Commits: [Conventional Commits](https://www.conventionalcommits.org/).

> **Enforcement gap**: this template does not run commitlint or any
> hard pre-commit check. Conventional Commits is honored by author
> discipline plus human PR review. The only automated enforcement is
> `validate-release-pr.yml` (rejects closing keywords on develop → main
> PRs) and the regex-based filter in `generate-changelog.yml` (commits
> not matching `^(feat|fix|...): ` are silently dropped from the
> changelog). Authors writing `wip` or `update` commits will produce
> empty changelog entries.
>
> AI-agent attribution (Claude or Codex co-author trailers,
> `Claude-Session:`, "Generated with Claude Code / Codex", Codex task links)
> is switched off in `.claude/settings.json` (Codex:
> `commit_attribution = ""` in `~/.codex/config.toml`).
> `no-agent-attribution.yml` fails a PR that would make Claude or Codex a
> co-author (trailer or agent author/committer identity) and warns on the
> other marks; human co-authors always pass.

## Skill index

Invoke these via natural language; the harness routes by description. The
exception is `review-pack`, which is **manual-only** (`/review-pack`) — it
carries `disable-model-invocation: true`, so the model never auto-triggers it.

| Skill                                                       | When to use                                              |
| ----------------------------------------------------------- | -------------------------------------------------------- |
| [analyze](.claude/skills/analyze/SKILL.md)                  | Triage an issue, classify E0–E3, post a plan.            |
| [start](.claude/skills/start/SKILL.md)                      | Begin implementation after plan approval.                |
| [code-review](.claude/skills/code-review/SKILL.md)          | Review plan (pre-impl) or code (pre-merge).              |
| [resume](.claude/skills/resume/SKILL.md)                    | Read-only: rehydrate an in-flight issue and report the next step. |
| [review-pack](.claude/skills/review-pack/SKILL.md)          | Build a neutral context packet for an external reviewer (manual `/review-pack`). |
| [deploy-pipeline](.claude/skills/deploy-pipeline/SKILL.md)  | Pre-deploy checklist for this stack.                     |
| [changelog-reporter](.claude/skills/changelog-reporter/SKILL.md) | Append a date-based changelog entry on merge to develop. |
| [verify-sync](.claude/skills/verify-sync/SKILL.md)          | Verify CLAUDE.md / AGENTS.md ↔ workflows are in sync.    |

`start` writes code through the [implementer](.claude/agents/implementer.md)
subagent.

## Project conventions

- **Lint:** `npm run lint`
- **Typecheck:** `npm run typecheck`
- **Test:** `npm test`
- **Build:** `npm run build`
- **Run dev:** `npm run dev`

Hot paths (read these before changing them): src

## Effort classification (E0–E3)

`analyze` classifies every issue:

- **E0** — direct guidance + a `Verify:` line, no plan (typos, single-line fixes, doc tweaks).
- **E1** — short plan (≤5 bullets). Single file or small isolated change.
- **E2** — standard plan. Multi-file change within one domain.
- **E3** — full plan + business-impact section. Triggered for any issue
  touching: .

> The list above is editable. `analyze` reads it from this file on every
> invocation — no re-setup needed. Add new high-blast-radius areas as
> they emerge, remove ones that no longer apply.

Every E1–E3 plan ends with a **completion contract** — `Acceptance`,
`Out of scope`, `Verify` — that defines "done" before coding (see `analyze`).

Every plan also ends with `Exec: <model>/<effort>`, the profile that writes
the code (`sonnet/medium` or `sonnet/high`). Edit it before approving if you
want another. Table and rules: [AGENTS.md](AGENTS.md) → *Model and effort per
phase*.

Fable is never used unless you switch it on here: set the line below to
`fable` and `analyze` may plan with it and propose it for E3 and
business-logic work. Set it back to `off` when done:

premium-model: off

## Adversarial review (opt-in)

`start` can run a bounded adversarial review before the push (E2, E3 and
keyword-boosted E1): an independent reviewer judges the whole diff, each
verdict is recorded on the issue, and the maintainer is asked only for a
stop category. An E3 plan also gets one non-blocking second opinion before
you approve it. Off by default. To opt in, set the value on the line
below to `codex`. The reviewer CLI, installed and logged in where `start`
runs, is the first choice; without it `start` asks the reviewer on the PR
(`@codex review`), and with neither it goes on and records that no review
ran — a missing reviewer never blocks:

adversarial-reviewer: none

Rounds default to 2; a plan may set `adversarial-rounds: <n>` (1–3) in the
approved plan comment.

**Foundational principles** — what a review-driven change must never
break here (a breach stops the loop for the maintainer). List them, or
leave `none`:

- none

## What to NOT do here

- Do not bypass `start` to commit directly. The orchestration enforces review.
- Do not change branch protections or CI workflows without an issue.
- Do not introduce dependencies without justifying them in the plan.

## Pointers

- [AGENTS.md](AGENTS.md) — flow definitions, skill specs, escalation rules.
- `.github/workflows/` — CI, auto-PR, project lifecycle, changelog, doc sync.
