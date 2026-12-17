#!/usr/bin/env bash
# CORE: agnostic
# overnight-lane.sh — opt-in unattended lane for small issues (E0/E1).
#
# A deterministic runner, not an agent: it picks the work, launches one
# fresh agent session per iteration, and decides when to stop from
# evidence (Verify, CI, the reviewer's verdict), never from the agent's
# own "done". For an issue the maintainer labelled `lane/overnight` it
# reviews the plan, records the approval, lets `start` implement it, and
# squash-merges the PR into develop when every merge check passes. Any
# failing check leaves the PR open for the morning, with the reason.
#
# Usage (from the repository root, on the maintainer's machine):
#   overnight-lane.sh --dry-run             # what tonight would do; changes nothing
#   overnight-lane.sh --run                 # process up to LANE_MAX_ISSUES, one at a time
#   overnight-lane.sh --merge-check <issue> # merge checks for the issue's PR; changes nothing
#
# Exit codes: 0 done (see the summary), 10 nothing eligible, 2 usage,
# 20 tooling missing (git, gh, jq), 23 another run holds the lock.
# --merge-check: 0 mergeable, 3 not mergeable (reasons on stdout).
#
# Tunables (environment):
#   LANE_LABEL          opt-in label                          (lane/overnight)
#   LANE_MAX_ISSUES     issues per run, one at a time         (2)
#   LANE_MAX_ITER       agent sessions per issue              (3)
#   LANE_ISSUE_MINUTES  wall clock per issue                  (45)
#   LANE_MAX_TURNS      turns per agent session               (80)
#   LANE_MAX_FILES      merge: files changed, at most         (5)
#   LANE_MAX_LINES      merge: lines added + deleted, at most (150)
#   LANE_ALLOW_FEAT     1 lets type/feat issues in            (0)
#   LANE_PLAN_ROUNDS    plan review rounds before giving up   (2)
#   LANE_CI_WAIT        seconds to wait for pending CI        (900)
#   LANE_VERIFY_TIMEOUT seconds per Verify command            (600)
#   LANE_AGENT_CMD      agent command; the prompt is appended as the last
#                       argument (default: Claude Code, print mode, with
#                       .claude/lane-settings.json). It gets the session's
#                       profile in LANE_MODEL and LANE_EFFORT
#   LANE_WORKTREES      worktree root                (~/.workflow-lane/<repo>)
#   LANE_REPORT_ISSUE   issue that receives the night summary (none)
#
# Ledger: the agent posts with the maintainer's account, so a record on the
# issue proves nothing by itself. The runner keeps a ledger file (outside
# any worktree; the agent profile cannot write it) with the ids of the
# records it and adversarial-review.sh posted. A `[lane approval]`, a
# `[plan review]` or an `[adversarial review]` verdict counts only when its
# id is in the ledger and it was never edited; a plain `approved` comment never counts in the lane.
#
# Model and effort: `analyze` sessions run on opus/medium, `start` sessions on
# the approved plan's `Exec: <model>/<effort>` line (sonnet/medium when it is
# missing or not valid here; fable only with `premium-model: fable` in
# CLAUDE.md).
#
# The merge target is always `develop` (not configurable): never `main`.
#
# Requires git, gh (authenticated) and jq. The plan review and the code
# review use .github/scripts/adversarial-review.sh (reviewer CLI on this
# machine). Scheduling (launchd, cron, a scheduled agent task) is the
# maintainer's; this script ships none.

set -uo pipefail

LANE_LABEL="${LANE_LABEL:-lane/overnight}"
MAX_ISSUES="${LANE_MAX_ISSUES:-2}"
MAX_ITER="${LANE_MAX_ITER:-3}"
ISSUE_MIN="${LANE_ISSUE_MINUTES:-45}"
MAX_TURNS="${LANE_MAX_TURNS:-80}"
MAX_FILES="${LANE_MAX_FILES:-5}"
MAX_LINES="${LANE_MAX_LINES:-150}"
ALLOW_FEAT="${LANE_ALLOW_FEAT:-0}"
PLAN_ROUNDS="${LANE_PLAN_ROUNDS:-2}"
CI_WAIT="${LANE_CI_WAIT:-900}"
VERIFY_TIMEOUT="${LANE_VERIFY_TIMEOUT:-600}"
BASE=develop   # fixed on purpose: the lane never merges anywhere else
AR=".github/scripts/adversarial-review.sh"

E_NONE=10; E_USAGE=2; E_TOOL=20; E_LOCK=23; E_NO=3

die()  { printf 'overnight-lane: %s\n' "$2" >&2; exit "$1"; }
note() { printf 'overnight-lane: %s\n' "$*" >&2; }
usage() { sed -n '2,52p' "$0" | sed 's/^# \{0,1\}//' >&2; exit "$E_USAGE"; }

MODE=""; ARG_ISSUE=""
case "${1:-}" in
  --dry-run) MODE=dry ;;
  --run) MODE=run ;;
  --merge-check) MODE=merge; ARG_ISSUE="${2:-}"
    case "$ARG_ISSUE" in ''|*[!0-9]*) die "$E_USAGE" "--merge-check needs an issue number" ;; esac ;;
  *) usage ;;
esac

for bin in git gh jq; do
  command -v "$bin" >/dev/null 2>&1 || die "$E_TOOL" "required tool missing: $bin"
done
ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "$E_TOOL" "not inside a git repository"
cd "$ROOT" || die "$E_TOOL" "cannot cd to $ROOT"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/overnight-lane.XXXXXX")" || die "$E_TOOL" "mktemp failed"
trap 'rm -rf "$WORK"' EXIT
WT_ROOT="${LANE_WORKTREES:-$HOME/.workflow-lane/$(basename "$ROOT")}"
export LANE_LEDGER="$WT_ROOT/ledger"
mkdir -p "$WT_ROOT" && touch "$LANE_LEDGER" || die "$E_TOOL" "cannot write the ledger $LANE_LEDGER"

# --- Shared definitions ------------------------------------------------------

# Same keyword booster as analyze / adversarial-review.sh --check.
BOOSTER='breaking|breaking change|security|vulnerability|CVE|migration|migrate|production data|prod data|auth|authentication|authorization|rollback|revert'

# E3 domains, read from CLAUDE.md ("touching: a, b, c.") so an edit there
# applies at once. A domain never matches when unset.
e3_regex() {
  local line
  line=$(sed -nE 's/.*touching:[[:space:]]*(.*)$/\1/p' CLAUDE.md 2>/dev/null | head -1)
  line=${line%.}
  case "$line" in *'{{'*|'') return 0 ;; esac
  printf '%s\n' "$line" | tr ',' '\n' | sed -E 's/^[[:space:]]+|[[:space:]]+$//g; s/[`*]//g' \
    | grep -v '^$' | sed -E 's/[][\.^$*+?(){}|/]/\\&/g' | paste -sd '|' -
}
E3_RE="$(e3_regex)"

JQ_DEFS='
def body0: (.body // "");
def is_workflow: body0 | test("^\\s*(\\[|<!--)");
def is_plan: (is_workflow | not) and
  (body0 | test("(^|\\n)\\s*\\*\\*(Restatement|Plan|Guidance|Effort)\\*\\*"));
# In the ledger and never edited: the agent shares the account, so it could
# rewrite a genuine record.
def trusted: (.id as $i | $led | index($i) != null)
  and (.updated_at // .created_at) == .created_at;
def is_lane_approval: (body0 | test("^\\[lane approval\\] plan [0-9]+")) and trusted;
def lane_plan: body0 | capture("^\\[lane approval\\] plan (?<p>[0-9]+)").p | tonumber;
def is_plan_record: (body0 | test("^\\[plan review r[0-9]+\\]")) and trusted;
def is_record: body0 | test("^\\[adversarial review r[0-9]+\\]");
def is_state: body0 | startswith("<!-- workflow:state v");
def plan: [.[] | select(is_plan)] | last;
def plan_at: (plan | (.updated_at // .created_at // ""));
def plan_ver: plan_at;
'
CUR=0; ELIG=""
jqc() {
  jq -r --argjson led "$(grep -E '^[0-9]+$' "$LANE_LEDGER" | jq -sc .)" "$JQ_DEFS $1" "$WORK/c$CUR.json"
}

fetch_comments() { # $1 issue
  CUR="$1"
  gh api "repos/{owner}/{repo}/issues/$1/comments?per_page=100" --paginate > "$WORK/c$1.raw" 2>"$WORK/gh.err" \
    || { note "could not read comments of #$1: $(head -1 "$WORK/gh.err")"; return 1; }
  jq -s 'add // [] | sort_by(.created_at)' "$WORK/c$1.raw" > "$WORK/c$1.json"
}

fetch_issues() {
  gh issue list --state open --label "$LANE_LABEL" --limit 100 \
    --json number,title,body,labels,createdAt > "$WORK/issues.json" 2>"$WORK/gh.err" \
    || die "$E_TOOL" "could not list issues: $(head -1 "$WORK/gh.err")"
}
issue_field() { jq -r --argjson n "$1" ".[] | select(.number == \$n) | $2" "$WORK/issues.json"; }
labels_of()   { issue_field "$1" '[.labels[]?.name] | join("\n")'; }

# Plan facts for the current comments file.
plan_id()   { jqc 'plan | (.id // "")'; }
plan_body() { jqc 'plan | (.body // "")'; }
# "lane" when the runner itself approved the latest plan, else nothing. A
# plain `approved` comment does not count here: the agent posts with the
# maintainer's account, so the lane cannot tell whose it is.
approval() {
  jqc 'plan_at as $t | plan as $p
       | if $p == null then ""
         elif any(.[]; is_lane_approval and .created_at > $t and lane_plan == $p.id) then "lane"
         else "" end'
}
# Verify commands of the latest plan, one per line ("" for a manual: line).
verify_cmds() {
  plan_body | grep -E '^[[:space:]]*[-*]?[[:space:]]*\**Verify\**:' | while IFS= read -r l; do
    case "$l" in *manual:*) echo "manual:" ; continue ;; esac
    printf '%s\n' "$l" | sed -nE 's/^[^`]*`([^`]+)`.*/\1/p' | grep . || echo "manual:"
  done
}

# "<model> <effort>" for a `start` session: the latest plan's single valid
# `Exec:` line, else the default for E0/E1.
premium_on() {
  grep -qiE '^[[:space:]]*[-*]?[[:space:]]*`?premium-model:[[:space:]]*fable`?[[:space:]]*$' CLAUDE.md 2>/dev/null
}
exec_profile() {
  local v
  v=$(plan_body | tr -d '\r' | tr '[:upper:]' '[:lower:]' \
    | sed -nE 's/^[[:space:]]*([-*][[:space:]]+)?[*`]*exec[*`]*:[*`]*[[:space:]]*[*`]*([^[:space:]*`]*).*$/\2/p')
  case "$v" in
    sonnet/low|sonnet/medium|sonnet/high|opus/low|opus/medium|opus/high) ;;
    fable/low|fable/medium|fable/high)
      premium_on || { note "Exec '$v' ignored: premium-model is off"; v=sonnet/medium; } ;;
    '') v=sonnet/medium ;;
    *) note "Exec '$(printf '%s' "$v" | paste -sd ' ' -)' is not valid in the lane: using sonnet/medium"; v=sonnet/medium ;;
  esac
  printf '%s %s\n' "${v%/*}" "${v#*/}"
}

# Eligibility for one issue: sets ELIG to "ok" or "skip <reason>" (no
# subshell: it also leaves the issue's comments loaded for the caller).
eligible() { # $1 issue
  local n="$1" labels effort type text
  labels=$(labels_of "$n")
  printf '%s\n' "$labels" | grep -qx 'status: blocked' && { ELIG="skip status: blocked"; return; }
  effort=$(printf '%s\n' "$labels" | sed -n 's#^effort/\(E[0-3]\)$#\1#p' | head -1)
  case "$effort" in E0|E1|'') ;; *) ELIG="skip effort $effort (lane takes E0/E1)"; return ;; esac
  type=$(printf '%s\n' "$labels" | sed -n 's#^type/\(.*\)$#\1#p' | head -1)
  case "$type" in
    fix|docs|test|chore|refactor) ;;
    feat) [ "$ALLOW_FEAT" = 1 ] || { ELIG="skip type/feat (set LANE_ALLOW_FEAT=1)"; return; } ;;
    '') ELIG="skip no type label"; return ;;
    *) ELIG="skip type/$type"; return ;;
  esac
  fetch_comments "$n" || { ELIG="skip could not read comments"; return; }
  text="$(issue_field "$n" '(.title // "") + "\n" + (.body // "")')
$(plan_body)"
  if printf '%s\n' "$text" | grep -qiwE "$BOOSTER"; then ELIG="skip keyword booster in issue or plan"; return; fi
  if [ -n "$E3_RE" ] && printf '%s\n' "$text" | grep -qiwE "$E3_RE"; then ELIG="skip E3 domain in issue or plan"; return; fi
  if [ -n "$(plan_id)" ]; then
    [ -n "$effort" ] || { ELIG="skip plan without an effort label"; return; }
    verify_cmds > "$WORK/v$n"
    [ -s "$WORK/v$n" ] || { ELIG="skip plan has no Verify line"; return; }
    grep -qx 'manual:' "$WORK/v$n" && { ELIG="skip plan has a manual: Verify (lane needs executable Verify)"; return; }
  fi
  ELIG=ok
}

# Open PR of the issue branch (<type>/<issue>-…) into BASE, or nothing.
pr_of() {
  gh pr list --state open --base "$BASE" --limit 100 --json number,headRefName \
    --jq ".[] | select(.headRefName | test(\"^[a-z]+/$1-\")) | .number" 2>/dev/null | head -1
}

# --- Verify, CI and merge checks ---------------------------------------------

# Verify commands come from the approved plan. They run with a dead GitHub
# token, so a command can read the checkout but never act on GitHub.
run_cmd_timed() { # $1 dir, $2 command, $3 log; returns the command's exit (124 on timeout)
  local pid wd rc
  ( cd "$1" && GH_TOKEN=lane-verify-no-github GITHUB_TOKEN= GH_ENTERPRISE_TOKEN= bash -c "$2" ) > "$3" 2>&1 &
  pid=$!
  ( i=0; while [ "$i" -lt "$VERIFY_TIMEOUT" ]; do sleep 1; kill -0 "$pid" 2>/dev/null || exit 0; i=$((i + 1)); done
    : > "$3.timeout"; kill -TERM "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid"; rc=$?
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ -f "$3.timeout" ] && rc=124
  return "$rc"
}

# Runs every Verify command of the latest plan on <sha> in a scratch
# worktree. Appends "verify: <cmd> → exit <rc>" lines to $WORK/report.
verify_on() { # $1 issue, $2 sha
  local dir="$WORK/verify-$1" cmd rc all=0 i=0
  git fetch --quiet origin 2>/dev/null
  git worktree add --quiet --detach "$dir" "$2" 2>"$WORK/git.err" \
    || { echo "verify: cannot check out $2: $(head -1 "$WORK/git.err")" >> "$WORK/report"; return 1; }
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    i=$((i + 1))
    run_cmd_timed "$dir" "$cmd" "$WORK/verify-$1.$i.log"; rc=$?
    echo "verify: \`$cmd\` → exit $rc" >> "$WORK/report"
    [ "$rc" = 0 ] || all=1
  done < <(verify_cmds)
  git worktree remove --force "$dir" >/dev/null 2>&1
  [ "$i" -gt 0 ] || { echo "verify: no executable Verify command" >> "$WORK/report"; return 1; }
  return "$all"
}

# CI state of a PR: pass | pending | fail (statusCheckRollup on the head).
# No check reported yet counts as pending, never as green.
ci_state() { # $1 pr json file
  jq -r '[.statusCheckRollup[]?
          | if has("conclusion") or has("status") then
              (if (.status // "COMPLETED") != "COMPLETED" then "pending"
               elif (.conclusion // "") | IN("SUCCESS","NEUTRAL","SKIPPED") then "pass" else "fail" end)
            else
              (if (.state // "") | IN("SUCCESS") then "pass"
               elif (.state // "") | IN("PENDING","EXPECTED") then "pending" else "fail" end)
            end]
         | if any(. == "fail") then "fail" elif length == 0 or any(. == "pending") then "pending" else "pass" end' "$1"
}

# Every merge check for the issue's PR. Writes one line per failed check to
# $WORK/why (empty = mergeable) and the evidence to $WORK/report. Sets PR
# and HEAD_SHA. Returns 0 mergeable, 1 not mergeable, 2 CI still pending.
merge_checks() { # $1 issue
  local n="$1" pj="$WORK/pr$1.json" files lines paths ci last lid lsha lverdict esc lat fresh live
  : > "$WORK/why"; : > "$WORK/report"
  why() { echo "$1" >> "$WORK/why"; }
  PR=$(pr_of "$n"); HEAD_SHA=""
  [ -n "$PR" ] || { why "no open PR into $BASE for #$n"; return 1; }
  gh pr view "$PR" --json number,headRefName,headRefOid,baseRefName,isDraft,additions,deletions,changedFiles,files,statusCheckRollup,labels,reviews,comments \
    > "$pj" 2>"$WORK/gh.err" || { why "cannot read PR #$PR: $(head -1 "$WORK/gh.err")"; return 1; }
  HEAD_SHA=$(jq -r .headRefOid "$pj")
  fetch_comments "$n" || { why "cannot read comments of #$n"; return 1; }
  echo "pr: #$PR head $HEAD_SHA" >> "$WORK/report"

  # The lane's approval of the latest plan, and the lane label.
  [ -n "$(approval)" ] || why "the latest plan has no lane approval"
  printf '%s\n' "$(labels_of "$n")" | grep -qx "$LANE_LABEL" || why "issue lost the $LANE_LABEL label"
  printf '%s\n' "$(labels_of "$n")" | grep -qx 'status: blocked' && why "status: blocked"
  [ "$(jq -r .isDraft "$pj")" = false ] || why "PR is a draft"
  [ "$(jq -r .baseRefName "$pj")" = "$BASE" ] || why "PR base is not $BASE"
  jq -r .headRefName "$pj" | grep -qE "^[a-z]+/$n-" || why "PR head is not this issue's branch"

  # Size and paths.
  files=$(jq -r .changedFiles "$pj"); lines=$(jq -r '.additions + .deletions' "$pj")
  echo "size: $files files, $lines lines" >> "$WORK/report"
  [ "$files" -le "$MAX_FILES" ] || why "diff has $files files (max $MAX_FILES)"
  [ "$lines" -le "$MAX_LINES" ] || why "diff has $lines changed lines (max $MAX_LINES)"
  paths=$(jq -r '.files[]?.path' "$pj")
  if [ -n "$E3_RE" ] && printf '%s\n' "$paths" | grep -qiE "$E3_RE"; then why "a changed path matches an E3 domain"; fi
  if printf '%s\n' "$paths" | grep -qiwE "$BOOSTER"; then why "a changed path matches a booster keyword"; fi

  # Reviewer: the last adversarial record APPROVEs exactly this head, with
  # no stop tag; no active escalation; the review actually ran.
  last=$(jqc '[.[] | select(is_record)] | last | (.body // "")')
  lid=$(jqc '[.[] | select(is_record)] | last | (.id // "")')
  lverdict=$(printf '%s\n' "$last" | sed -nE '1s/^\[adversarial review r[0-9]+\] (APPROVE|REQUEST CHANGES).*/\1/p')
  lsha=$(printf '%s\n' "$last" | sed -nE '1s/.*reviewed ([0-9a-f]+).*/\1/p')
  echo "review: ${lverdict:-none} on ${lsha:-—}" >> "$WORK/report"
  if [ "$lverdict" != APPROVE ]; then why "no reviewer APPROVE (last verdict: ${lverdict:-none})"
  elif [ -z "$lsha" ] || ! case "$HEAD_SHA" in "$lsha"*) true ;; *) false ;; esac; then
    why "reviewer APPROVE is on ${lsha}, not on the PR head ${HEAD_SHA}"
  fi
  [ -z "$lid" ] || [ "$(jqc '[.[] | select(is_record)] | last | trusted')" = true ] \
    || why "the last review record was not posted by the review script, or was edited (not in the lane ledger as posted)"
  printf '%s\n' "$last" | grep -qF '[stop:' && why "the review tags a stop category"
  # Pre-merge freshness: PR feedback newer than the last review record (a
  # late bot or human review, an inline comment) is judged by `start`
  # first. Workflow records ("[…]") and review requests ("@… review") are
  # not feedback.
  lat=$(jqc '[.[] | select(is_record)] | last | (.created_at // "")')
  if ! gh api "repos/{owner}/{repo}/pulls/$PR/comments?per_page=100" --paginate > "$WORK/inline$n.raw" 2>/dev/null; then
    why "cannot read the PR's inline comments (freshness unknown)"; echo '[]' > "$WORK/inline$n.raw"
  fi
  fresh=$(jq -s --arg t "$lat" --slurpfile pr "$pj" '
      def fb: (.body // "") | test("^\\s*(\\[|@[A-Za-z0-9-]+ review\\b)") | not;
      ((add // []) | map({at: .created_at, b: .body}))
      + ($pr[0].comments // [] | map({at: .createdAt, b: .body}))
      + ($pr[0].reviews // [] | map(select(.state != "COMMENTED" or (.body // "") != "") | {at: .submittedAt, b: (.body // .state)}))
      | map(select(.at > $t and (. | {body: .b} | fb))) | length' "$WORK/inline$n.raw")
  [ "${fresh:-0}" = 0 ] || why "PR has $fresh review comment(s) newer than the last review record"
  jq -e '[.reviews[]? | select(.state == "CHANGES_REQUESTED")] | length > 0' "$pj" >/dev/null \
    && why "a PR review requests changes"
  esc=$(jqc '[.[] | select(is_state)] | last | (.body // "")' | sed -n 's/^- escalation: //p' | head -1)
  case "$esc" in ""|none) ;; *) why "escalation active: $esc" ;; esac
  jqc '[.[] | select(is_state)] | last | (.body // "")' | grep -q '^- reviewer: not run' \
    && why "adversarial review not run"

  # Verify on the head, then CI.
  verify_on "$n" "$HEAD_SHA" || why "Verify does not pass on $HEAD_SHA"
  ci=$(ci_state "$pj"); echo "ci: $ci" >> "$WORK/report"
  [ "$ci" = fail ] && why "CI failing on $HEAD_SHA"
  if [ "$ci" = pending ]; then
    if [ -s "$WORK/why" ]; then why "CI still pending on $HEAD_SHA"
    else why "CI still pending on $HEAD_SHA"; return 2; fi
  fi
  [ -s "$WORK/why" ] && return 1

  # Last, after Verify and the CI wait: the opt-in as it is now. The issue
  # list is read once per pass, so a label changed meanwhile is not in it.
  live=$(gh api "repos/{owner}/{repo}/issues/$n" 2>/dev/null | jq -r '.state // "open", (.labels[]?.name)' 2>/dev/null) || live=""
  if [ -z "$live" ]; then why "cannot re-read the labels of #$n"
  else
    printf '%s\n' "$live" | grep -qx "$LANE_LABEL" || why "issue lost the $LANE_LABEL label"
    printf '%s\n' "$live" | grep -qx 'status: blocked' && why "status: blocked"
    printf '%s\n' "$live" | head -1 | grep -qx open || why "issue lost the lane: it is closed"
  fi
  [ -s "$WORK/why" ] && return 1
  return 0
}

# --- Agent -------------------------------------------------------------------

agent_run() { # $1 issue, $2 worktree, $3 prompt, $4 "<model> <effort>"; appends denials/cost to $WORK/agent$1
  local n="$1" wt="$2" prompt="$3" model="${4% *}" effort="${4#* }" out="$WORK/agent-out.$1.$ITER" rc
  local remaining=$(( DEADLINE - $(date +%s) ))
  [ "$remaining" -gt 60 ] || return 124
  if [ -n "${LANE_AGENT_CMD:-}" ]; then
    ( cd "$wt" && WORKFLOW_LANE=overnight LANE_MODEL="$model" LANE_EFFORT="$effort" bash -c "$LANE_AGENT_CMD \"\$1\"" _ "$prompt" ) > "$out" 2>&1 &
  else
    command -v claude >/dev/null 2>&1 || { echo "agent: claude CLI not found (set LANE_AGENT_CMD)" >> "$WORK/agent$n"; return 127; }
    ( cd "$wt" && WORKFLOW_LANE=overnight claude -p --model "$model" --effort "$effort" --settings .claude/lane-settings.json \
        --output-format json --max-turns "$MAX_TURNS" "$prompt" ) > "$out" 2>&1 &
  fi
  local pid=$! wd
  ( i=0; while [ "$i" -lt "$remaining" ]; do sleep 1; kill -0 "$pid" 2>/dev/null || exit 0; i=$((i + 1)); done
    : > "$out.timeout"; kill -TERM "$pid" 2>/dev/null; sleep 5; kill -KILL "$pid" 2>/dev/null ) >/dev/null 2>&1 &
  wd=$!
  wait "$pid"; rc=$?
  kill "$wd" 2>/dev/null; wait "$wd" 2>/dev/null
  [ -f "$out.timeout" ] && rc=124
  {
    echo "session $ITER ($model/$effort): exit $rc$( [ "$rc" = 124 ] && echo ' (timed out)')"
    jq -r '(if .total_cost_usd then "  cost: $\(.total_cost_usd)" else empty end),
           (.permission_denials[]? | "  denied: \(.tool_name) \(.tool_input.command // (.tool_input | tostring))")' \
      "$out" 2>/dev/null || true
  } >> "$WORK/agent$n"
  return "$rc"
}

PREAMBLE='Overnight lane run (WORKFLOW_LANE=overnight). Nobody is watching: never wait for an answer. Follow the skill'"'"'s *Overnight lane mode* section. Never merge, and never post `[lane approval]` or `[plan review]` records: the runner does.'

ensure_worktree() { # $1 issue → prints the path
  local wt="$WT_ROOT/$1"
  if [ -d "$wt/.git" ] || [ -f "$wt/.git" ]; then echo "$wt"; return 0; fi
  mkdir -p "$WT_ROOT"
  git fetch --quiet origin "$BASE" 2>/dev/null
  git worktree add --quiet --detach "$wt" "origin/$BASE" >/dev/null 2>"$WORK/git.err" \
    || { note "worktree for #$1 failed: $(head -1 "$WORK/git.err")"; return 1; }
  echo "$wt"
}

post() { # $1 issue, $2 file; prints the new comment id
  local url
  url=$(gh issue comment "$1" --body-file "$2" 2>"$WORK/gh.err") \
    || { note "could not comment on #$1: $(head -1 "$WORK/gh.err")"; return 1; }
  echo "${url##*issuecomment-}"
}

# --- Per-issue loop ----------------------------------------------------------

# Sets OUTCOME (merged | open | blocked | stopped) and REASON.
process_issue() { # $1 issue
  local n="$1" wt state lr pid pver rnd rc last_pr plan_n id
  DEADLINE=$(( $(date +%s) + ISSUE_MIN * 60 )); ITER=0; : > "$WORK/agent$n"; : > "$WORK/report"
  wt=$(ensure_worktree "$n") || { OUTCOME=stopped; REASON="could not create the worktree"; return; }
  for _ in $(seq 1 $(( MAX_ITER * 3 + 6 ))); do   # hard bound on loop turns
    [ "$(date +%s)" -lt "$DEADLINE" ] || { OUTCOME=stopped; REASON="time cap (${ISSUE_MIN} min)"; return; }
    fetch_issues
    if [ "$(issue_field "$n" .number)" != "$n" ]; then OUTCOME=stopped; REASON="issue closed or label removed"; return; fi
    eligible "$n"; state="$ELIG"
    case "$state" in
      ok) ;;
      "skip status: blocked") OUTCOME=blocked; REASON="status: blocked — see the escalation"; return ;;
      *) OUTCOME=stopped; REASON="no longer eligible: ${state#skip }"; return ;;
    esac

    # 1. A plan.
    pid=$(plan_id)
    if [ -z "$pid" ]; then
      ITER=$((ITER + 1)); [ "$ITER" -le "$MAX_ITER" ] || { OUTCOME=stopped; REASON="session cap ($MAX_ITER)"; return; }
      agent_run "$n" "$wt" "/analyze #$n $PREAMBLE" "opus medium" || true
      continue
    fi

    # 2. Approval of that plan: the lane's own, after a plan review.
    if [ -z "$(approval)" ]; then
      plan_n=$(jqc '[.[] | select(is_plan_record)] | length')
      lr=$(jqc '[.[] | select(is_plan_record)] | last | (.body // "") | split("\n")[0]')
      pver=$(jqc 'plan_ver')
      if [ "$lr" = "${lr%% — plan $pid @ $pver}" ]; then lr=""; fi   # a review of another plan or version
      if printf '%s' "$lr" | grep -qE "^\[plan review r[0-9]+\] REQUEST CHANGES — plan "; then
        # The latest plan was already rejected: the agent revises it.
        [ "$plan_n" -lt "$PLAN_ROUNDS" ] || { OUTCOME=stopped; REASON="plan not approved after $plan_n review rounds"; return; }
        ITER=$((ITER + 1)); [ "$ITER" -le "$MAX_ITER" ] || { OUTCOME=stopped; REASON="session cap ($MAX_ITER)"; return; }
        agent_run "$n" "$wt" "/analyze #$n $PREAMBLE The latest plan review requested changes: post a revised plan that resolves each Bloqueante." "opus medium" || true
        continue
      fi
      rnd=$((plan_n + 1))
      [ "$rnd" -le "$PLAN_ROUNDS" ] || { OUTCOME=stopped; REASON="plan not approved after $plan_n review rounds"; return; }
      ( cd "$wt" && git fetch --quiet origin "$BASE" && git checkout --quiet --detach "origin/$BASE" ) 2>/dev/null
      ( cd "$wt" && LANE_LABEL="$LANE_LABEL" bash "$AR" "$n" --plan-round "$rnd" ) > "$WORK/plan.out" 2>&1; rc=$?
      case "$rc" in
        0)
          if grep -qF '[stop:' "$WORK/plan.out"; then OUTCOME=stopped; REASON="plan review tags a stop category"; return; fi
          printf '[lane approval] plan %s @ %s — plan review r%s APPROVE\n\nApproved by the overnight lane (label `%s`). The maintainer can withdraw it by removing the label.\n' \
            "$pid" "$pver" "$rnd" "$LANE_LABEL" > "$WORK/approval.md"
          id=$(post "$n" "$WORK/approval.md") && echo "$id" >> "$LANE_LEDGER" ;;
        10) : ;;   # next turn: the agent revises the plan
        *) OUTCOME=stopped; REASON="plan review could not run (exit $rc): $(tail -1 "$WORK/plan.out")"; return ;;
      esac
      continue
    fi

    # 3. A PR that passes every check is merged; otherwise `start` goes on.
    merge_checks "$n"; rc=$?
    if [ "$rc" = 2 ]; then
      local waited=0
      while [ "$rc" = 2 ] && [ "$waited" -lt "$CI_WAIT" ] && [ "$(date +%s)" -lt "$DEADLINE" ]; do
        sleep 60; waited=$((waited + 60)); merge_checks "$n"; rc=$?
      done
    fi
    if [ "$rc" = 0 ]; then
      if gh pr merge "$PR" --squash --match-head-commit "$HEAD_SHA" >"$WORK/merge.out" 2>&1; then
        MERGE_SHA=$(gh pr view "$PR" --json mergeCommit --jq '.mergeCommit.oid // ""' 2>/dev/null)
        OUTCOME=merged; REASON="PR #$PR squash-merged into $BASE as ${MERGE_SHA:-?} (revert: git revert ${MERGE_SHA:-<sha>})"
        git worktree remove --force "$wt" >/dev/null 2>&1
      else
        OUTCOME=open; REASON="merge refused: $(tail -1 "$WORK/merge.out")"
      fi
      return
    fi
    # Not mergeable. Hard reasons leave the PR for the maintainer; the rest
    # is work `start` can still do (implement, review on the head, CI fix).
    if grep -qE 'max [0-9]|E3 domain|booster|stop category|escalation active|not run|lost the|re-read the labels|status: blocked|draft|PR base|PR head|ledger' "$WORK/why"; then
      OUTCOME=open; REASON="PR #$PR left open: $(paste -sd ';' "$WORK/why")"; return
    fi
    if [ "$rc" = 2 ]; then OUTCOME=open; REASON="PR #$PR left open: CI still pending after ${CI_WAIT}s"; return; fi
    last_pr="$PR"
    ITER=$((ITER + 1))
    if [ "$ITER" -gt "$MAX_ITER" ]; then
      OUTCOME=open; REASON="session cap ($MAX_ITER)${last_pr:+; PR #$last_pr left open}: $(paste -sd ';' "$WORK/why")"; return
    fi
    agent_run "$n" "$wt" "/start #$n $PREAMBLE${last_pr:+ PR #$last_pr exists; not mergeable yet: $(paste -sd ';' "$WORK/why")}" "$(exec_profile)" || true
  done
  OUTCOME=stopped; REASON="loop bound reached"
}

lane_comment() { # $1 issue
  {
    printf '[lane] %s — %s\n\n' "$OUTCOME" "$REASON"
    printf -- '- sessions: %s of %s; wall clock: %s min\n' "$ITER" "$MAX_ITER" "$(( ( $(date +%s) - DEADLINE + ISSUE_MIN * 60 ) / 60 ))"
    [ -s "$WORK/report" ] && sed 's/^/- /' "$WORK/report"
    [ -s "$WORK/agent$1" ] && { printf '\nAgent sessions:\n'; sed 's/^/    /' "$WORK/agent$1"; }
    [ -d "$WT_ROOT/$1" ] && printf '\nWorktree kept: `%s`\n' "$WT_ROOT/$1"
  } > "$WORK/lane$1.md"
  post "$1" "$WORK/lane$1.md" >/dev/null
}

# --- Modes -------------------------------------------------------------------

# Candidates, oldest first; an issue already in progress goes first (WIP = 1).
candidates() {
  jq -r 'sort_by(.createdAt)
         | (map(select([.labels[]?.name] | index("status: in progress"))) + map(select(([.labels[]?.name] | index("status: in progress")) | not)))
         | .[].number' "$WORK/issues.json"
}

mode_dry() {
  fetch_issues
  local n st any=0
  for n in $(candidates); do
    eligible "$n"; st="$ELIG"
    if [ "$st" = ok ]; then
      any=1
      if [ -z "$(plan_id)" ]; then echo "#$n eligible — next: analyze"
      elif [ -z "$(approval)" ]; then echo "#$n eligible — next: plan review"
      elif [ -n "$(pr_of "$n")" ]; then echo "#$n eligible — next: merge checks on PR #$(pr_of "$n")"
      else echo "#$n eligible — next: start"; fi
    else
      echo "#$n ${st}"
    fi
  done
  [ "$any" = 1 ] || { echo "nothing eligible"; exit "$E_NONE"; }
}

mode_merge() {
  fetch_issues
  [ "$(issue_field "$ARG_ISSUE" .number)" = "$ARG_ISSUE" ] || die "$E_USAGE" "#$ARG_ISSUE is not an open issue with the $LANE_LABEL label"
  merge_checks "$ARG_ISSUE"; local rc=$?
  cat "$WORK/report"
  if [ "$rc" = 0 ]; then echo "mergeable"; exit 0; fi
  sed 's/^/not mergeable: /' "$WORK/why"
  exit "$E_NO"
}

mode_run() {
  local lock; lock="$(git rev-parse --git-common-dir)/overnight-lane.lock"
  if ! mkdir "$lock" 2>/dev/null; then
    if kill -0 "$(cat "$lock/pid" 2>/dev/null)" 2>/dev/null; then die "$E_LOCK" "another run holds $lock"; fi
    rm -rf "$lock"; mkdir "$lock" || die "$E_LOCK" "cannot take $lock"
  fi
  echo $$ > "$lock/pid"
  trap 'rm -rf "$WORK" "'"$lock"'"' EXIT
  fetch_issues
  local done_n=0 n st summary="$WORK/summary.md"
  printf '[lane] night %s\n\n' "$(date +%Y-%m-%d)" > "$summary"
  for n in $(candidates); do
    [ "$done_n" -lt "$MAX_ISSUES" ] || break
    eligible "$n"; st="$ELIG"
    [ "$st" = ok ] || { printf -- '- #%s skipped: %s\n' "$n" "${st#skip }" >> "$summary"; continue; }
    done_n=$((done_n + 1))
    note "#$n: start"
    process_issue "$n"
    note "#$n: $OUTCOME — $REASON"
    lane_comment "$n"
    printf -- '- #%s %s: %s\n' "$n" "$OUTCOME" "$REASON" >> "$summary"
  done
  cat "$summary"
  [ -n "${LANE_REPORT_ISSUE:-}" ] && post "$LANE_REPORT_ISSUE" "$summary" >/dev/null
  [ "$done_n" -gt 0 ] || exit "$E_NONE"
}

case "$MODE" in
  dry) mode_dry ;;
  run) mode_run ;;
  merge) mode_merge ;;
esac
