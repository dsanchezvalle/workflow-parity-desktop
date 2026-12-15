# Decision record template

Optional long form for a big or structural decision, software or design. The
one-line decision log entry is the default; use this only when one line
cannot carry the context.

- **Where:** the repo's existing ADR folder (e.g. `docs/adr/`), with its own
  numbering and format. If there is none: `docs/decisions/NNNN-slug.md`,
  numbered from `0001`.
- Plain project wording: no references to the process that produced it.
- Link it from the decision's log line, with a path that works from the
  repo root.

Copy from here:

```markdown
# NNNN. <decision, in a few words>

- Date: YYYY-MM-DD
- Type: software | design

## Context

<what forced a choice: the problem, the constraints, what was known>

## Decision

<what was decided>

## Alternatives ruled out

- <alternative> — <why not>

## Consequences

<what gets easier, what gets harder, what to revisit and when>

## Links

- <PR, benchmark, audit; for design: mock or screenshot, from any tool>
```
