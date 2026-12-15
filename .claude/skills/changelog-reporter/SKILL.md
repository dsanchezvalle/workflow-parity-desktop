---
name: changelog-reporter
description: Append a date-grouped entry to CHANGELOG.md when commits land on develop. Use when the user says "update the changelog" or as part of the generate-changelog workflow.
---

# changelog-reporter

Date-based, no version numbers. The changelog is a human-readable log of what
changed and when, not a release artifact.

## Trigger

Push to `develop`. The `generate-changelog.yml` workflow invokes this skill
in CI — it skips its own `chore(changelog): update` commits via a job-level
`if:` subject guard (not `[skip ci]`, which would poison the develop→main
release boundary). Locally, the user can invoke it manually.

## Behavior

1. Determine the cut: read the most recent date heading in `CHANGELOG.md`
   (format `## YYYY-MM-DD`). Collect all merge-commit subjects on `develop`
   since that date.
   - If `CHANGELOG.md` does not exist, create it.
   - If no heading exists, collect from the first commit.
2. Group commits by **today's date** (UTC):
   ```
   ## YYYY-MM-DD

   - <type>: <subject> (#<issue>)
   - ...
   ```
3. Order within a date: `feat` first, then `fix`, then everything else,
   alphabetical within each group.
4. Skip commits whose subject contains `[skip changelog]`.
5. Skip merge commits whose only purpose is back-merge (`back-merge: ...`).
6. Commit the change with subject `chore(changelog): update`. Do **not** add
   `[skip ci]`: the bot pushes with `GITHUB_TOKEN` (which never re-triggers
   workflows), and a `[skip ci]` marker would later block the develop→main
   release PR and silence back-merge on the squash to main. The
   workflow excludes this commit from future runs by matching its subject.

## Logged decisions

On every run, `.github/scripts/changelog-decisions.sh` also publishes lasting
decisions (AGENTS.md → *Decision-breadcrumb convention*):

- **Source:** conversation comments that start with `[decision log]`, on the
  last 30 PRs merged into `develop` and on the issues their bodies close
  (`Closes #N`). Only comments by an owner, member or collaborator count.
  Plain `[decision]` comments and review records are never published.
- **Line:** `- decision(<area>): <text> (#<PR>)` under the PR's merge date.
  First line of the comment only, as plain text: HTML and mentions are
  neutralized and closing keywords dropped. A comment without `<area>:` is
  filed under `general`.
- **When:** independent of the date cut and of new commits. A comment posted
  after the merge, or missed because the API failed, is published on a later
  push while its PR is among the last 30.
- **Once:** a decision whose area and text are already in `CHANGELOG.md` is
  skipped. If an issue has several PRs, the oldest one gets the line.
- **To correct or remove a line,** edit (or delete) both the comment and the
  changelog line. Changing only one brings the other version back on the next
  run.
- An API failure logs a warning; the commit entries are written anyway.

## Format invariants

- No version numbers. No `vX.Y.Z` headings.
- Date format strictly `YYYY-MM-DD` in UTC.
- Issue references as GitHub auto-links: `(#123)` not full URLs.
- One blank line between sections.

## Hard rules

- Never rewrite history. Only append above the most recent date heading or
  add a new heading.
- Never include the closing-keyword form (`fixes #123`); use the bare
  reference `(#123)`. Closing keywords on `develop` would close the issue
  prematurely.
- If the workflow runs with no new commits and no new logged decisions,
  exit 0 and write nothing.
