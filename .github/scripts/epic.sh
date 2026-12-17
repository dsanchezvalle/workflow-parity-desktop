#!/usr/bin/env bash
# CORE: agnostic
# epic.sh — macro triage: split proposals, delivery groups and epic status.
#
# One script, five subcommands (see AGENTS.md → *Macro triage*):
#
#   epic.sh split <issue> [--apply]   Read the latest `[split proposal]` on
#                                     <issue>, check it and its dedicated
#                                     approval; print what would be done. With
#                                     --apply, create the pieces (idempotent).
#   epic.sh approval <child>          Print `approved <proposal-id> <approval-id>`
#                                     when <child> is an E0/E1 piece whose plan
#                                     came inline in an approved proposal; else
#                                     `none: <reason>`. Exit 0 either way.
#   epic.sh group <issue>             Print <issue> and the members of its
#                                     latest `[delivery group]`, one per line.
#   epic.sh pr-issues <branch> [<body-file>]
#                                     Print the issues a PR moves: the branch
#                                     issue plus the members of its delivery
#                                     group (intersected with the `Closes #N`
#                                     of <body-file> when given).
#   epic.sh sync <issue>              After a child changed (opened, closed,
#                                     reopened, started): link it to its parent
#                                     if needed and bring the parent's state in
#                                     line. A no-op for an issue without an
#                                     epic parent.
#
# Only comments by an OWNER, MEMBER or COLLABORATOR count. Comment text is
# data: Python reads it from the API and never passes it to a shell. Writes go
# through `gh api ... --input -` with a JSON body.
#
# `sync` updates the board when PROJECT_NUMBER, OWNER and REPO are set (it
# runs .github/scripts/project-status-set.sh, as the other workflows do, with
# PROJECTS_TOKEN as its token when that is set).
#
# Exit: 0 ok, 1 invalid proposal / not approved / GitHub error, 2 usage.
# Needs `gh` (authenticated) and `python3`.
set -euo pipefail

EPIC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export EPIC_DIR
exec python3 - "$@" <<'PY'
import datetime
import json
import os
import re
import subprocess
import sys
import urllib.parse

MAINT = {"OWNER", "MEMBER", "COLLABORATOR"}
TYPES = {"feat", "fix", "docs", "refactor", "chore", "test"}
STATUS = ["status: backlog", "status: ready", "status: in progress",
          "status: in review", "status: done", "status: blocked"]
EPIC_LABEL = "type/epic"
GROUP_MAX = 3
APPROVAL_RE = re.compile(
    r"^(approved|aproved|approve|aprobado|aprobada|aprovado)[\s.,;:!)-]*"
    r"((gracias|thanks|thank you|ok|lgtm)[\s.,;:!]*)*$")
SPLIT_KEY = re.compile(r"<!-- workflow:split #(\d+) (S\d+) -->")
PARENT_KEY = re.compile(r"<!-- workflow:parent #(\d+) -->")
CLOSES_RE = re.compile(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?\s+#(\d+)\b", re.I)


class Fail(Exception):
    pass


def warn(msg):
    print("::warning::epic.sh: %s" % msg, file=sys.stderr)


# --- GitHub ------------------------------------------------------------------

def gh(path, method="GET", body=None, paginate=False, allow_404=False):
    cmd = ["gh", "api", path]
    if method != "GET":
        cmd += ["-X", method]
    if body is not None:
        cmd += ["--input", "-"]
    if paginate:
        cmd.append("--paginate")
    run = subprocess.run(cmd, input=(json.dumps(body).encode() if body is not None else None),
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=120)
    if run.returncode != 0:
        err = run.stderr.decode("utf-8", "replace")
        if allow_404 and "404" in err:
            return None
        raise Fail("gh api %s %s failed: %s" % (method, path.split("?")[0], err.strip()[:200]))
    text = run.stdout.decode("utf-8", "replace")
    if not text.strip():
        return None
    if not paginate:
        return json.loads(text)
    items, pos, dec = [], 0, json.JSONDecoder()
    while text[pos:].strip():
        pos += len(text[pos:]) - len(text[pos:].lstrip())
        page, pos = dec.raw_decode(text, pos)
        items.extend(page if isinstance(page, list) else [page])
    return items


def issue(n):
    return gh("repos/{owner}/{repo}/issues/%d" % n)


def comments(n):
    got = gh("repos/{owner}/{repo}/issues/%d/comments?per_page=100" % n, paginate=True) or []
    return sorted(got, key=lambda c: (c.get("created_at", ""), c.get("id", 0)))


def labels_of(obj):
    return [l["name"] if isinstance(l, dict) else l for l in obj.get("labels", [])]


def add_labels(n, names):
    if names:
        gh("repos/{owner}/{repo}/issues/%d/labels" % n, "POST", {"labels": names})


def remove_label(n, name):
    gh("repos/{owner}/{repo}/issues/%d/labels/%s" % (n, urllib.parse.quote(name, safe="")),
       "DELETE", allow_404=True)


def set_status(n, current, status):
    """Leave exactly one status label (plus `blocked`, which rides along)."""
    for name in current:
        if name in STATUS and name != status and name != "status: blocked":
            remove_label(n, name)
    if status not in current:
        add_labels(n, [status])


def comment(n, body):
    return gh("repos/{owner}/{repo}/issues/%d/comments" % n, "POST", {"body": body})


def board(n, column):
    number = os.environ.get("PROJECT_NUMBER", "")
    if not number:
        return
    env = dict(os.environ, NUMBER=number, ISSUE=str(n), STATUS=column)
    if os.environ.get("PROJECTS_TOKEN"):
        env["GH_TOKEN"] = os.environ["PROJECTS_TOKEN"]   # user-owned boards
    script = os.path.join(os.environ.get("EPIC_DIR", ".github/scripts"), "project-status-set.sh")
    run = subprocess.run(["bash", script], env=env)
    if run.returncode != 0:
        warn("board update for #%d failed" % n)


# --- comment predicates ------------------------------------------------------

def body0(c):
    return (c.get("body") or "").lstrip()


def is_maint(c):
    return c.get("author_association", "") in MAINT


def is_actions_bot(c):
    return (c.get("user") or {}).get("login") == "github-actions[bot]"


def is_workflow(c):
    return body0(c).startswith("[") or body0(c).startswith("<!--")


def is_approval(c):
    if not is_maint(c) or is_workflow(c):
        return False
    b = re.sub(r"[*_`]", "", body0(c).lower()).strip()
    return "?" not in b and bool(APPROVAL_RE.match(b))


def is_proposal(c):
    return is_maint(c) and body0(c).startswith("[split proposal]")


def edited_at(c):
    return max(c.get("created_at", ""), c.get("updated_at") or "")


# --- proposal ----------------------------------------------------------------

PIECE_RE = re.compile(r"^###\s+(S\d+)\s*[—–:-]+\s*(.+?)\s*$")
META_SPLIT = re.compile(r"\s*[·|;]\s*")


def parse(text):
    head, pieces, cur, in_plan = {}, [], None, False
    for raw in text.splitlines()[1:]:
        line = raw.rstrip()
        m = PIECE_RE.match(line.strip())
        if m:
            cur = {"id": m.group(1), "title": m.group(2), "meta": {}, "plan": []}
            pieces.append(cur)
            in_plan = False
            continue
        if cur is None:
            m = re.match(r"^\s*(Kind|Outcome|Milestone)\s*:\s*(.*)$", line, re.I)
            if m:
                head[m.group(1).lower()] = m.group(2).strip()
            continue
        if in_plan:
            cur["plan"].append(line)
            continue
        s = line.strip()
        m = re.match(r"^-\s*Plan\s*:\s*(.*)$", s, re.I)
        if m:
            in_plan = True
            if m.group(1).strip():
                cur["plan"].append(m.group(1).strip())
            continue
        if s.startswith("-") and ":" in s:
            for part in META_SPLIT.split(s.lstrip("- ").strip()):
                if ":" in part:
                    k, v = part.split(":", 1)
                    cur["meta"][k.strip().lower()] = v.strip()
    for p in pieces:
        lines = [l for l in p["plan"]]
        while lines and not lines[-1].strip():
            lines.pop()
        text_plan = "\n".join(lines)
        indent = min((len(l) - len(l.lstrip()) for l in lines if l.strip()), default=0)
        p["plan"] = "\n".join(l[indent:] for l in lines).strip()
        if p["plan"].lower() in ("", "none", "—", "-"):
            p["plan"] = ""
    return head, pieces


def none_value(v):
    return (v or "").strip().lower() in ("", "none", "—", "-", "n/a")


def validate(head, pieces):
    errs = []
    kind = head.get("kind", "").lower()
    if kind not in ("epic", "several"):
        errs.append("Kind must be `epic` or `several`")
    if kind == "epic" and none_value(head.get("outcome")):
        errs.append("an epic needs an Outcome")
    if len(pieces) < 2:
        errs.append("a split needs at least 2 pieces")
    ids = [p["id"] for p in pieces]
    if len(set(ids)) != len(ids):
        errs.append("piece ids repeat")
    groups = {}
    for p in pieces:
        meta, pid = p["meta"], p["id"]
        eff = meta.get("effort", "").upper()
        p["effort"] = eff
        if eff not in ("E0", "E1", "E2", "E3"):
            errs.append("%s: Effort must be E0–E3" % pid)
        typ = meta.get("type", "").lower()
        p["type"] = typ
        if typ not in TYPES:
            errs.append("%s: Type must be one of %s" % (pid, ", ".join(sorted(TYPES))))
        p["area"] = meta.get("area", "").strip()
        if not p["area"]:
            errs.append("%s: Area is missing" % pid)
        grp = meta.get("group", "")
        p["group"] = "" if none_value(grp) else grp.strip()
        after = meta.get("after", "")
        p["after"] = [] if none_value(after) else [a.strip() for a in re.split(r"[ ,]+", after) if a.strip()]
        for a in p["after"]:
            if a not in ids or a == pid:
                errs.append("%s: After names unknown piece %s" % (pid, a))
        m = re.match(r"^#(\d+)$", p["title"])
        p["existing"] = int(m.group(1)) if m else None
        if p["group"]:
            if eff not in ("E0", "E1"):
                errs.append("%s: only E0/E1 pieces join a delivery group (E2 and E3 ship alone)" % pid)
            groups.setdefault(p["group"], []).append(p)
        if p["existing"] is None and eff in ("E0", "E1"):
            if not p["plan"]:
                errs.append("%s: an E0/E1 piece carries its plan inline" % pid)
            elif "verify" not in p["plan"].lower():
                errs.append("%s: the inline plan needs a Verify line" % pid)
            elif eff == "E1" and not ("acceptance" in p["plan"].lower()
                                      and "out of scope" in p["plan"].lower()):
                errs.append("%s: an E1 plan needs Acceptance and Out of scope" % pid)
        if eff in ("E2", "E3") and p["plan"]:
            errs.append("%s: E2/E3 pieces get their own analyze — leave Plan: none" % pid)
    for name, members in groups.items():
        if len(members) < 2:
            errs.append("group %s has one piece — drop the group" % name)
        if len(members) > GROUP_MAX:
            errs.append("group %s has %d pieces (max %d)" % (name, len(members), GROUP_MAX))
        if len({m["area"] for m in members}) > 1:
            errs.append("group %s mixes areas" % name)
    return errs


def proposal_state(n, cs=None):
    """(proposal comment, approval comment or None, reason)."""
    cs = comments(n) if cs is None else cs
    props = [c for c in cs if is_proposal(c)]
    if not props:
        return None, None, "no [split proposal] on #%d" % n
    prop = props[-1]
    after = edited_at(prop)
    apps = [c for c in cs if is_approval(c) and c.get("created_at", "") > after]
    if not apps:
        return prop, None, "no dedicated approval newer than the latest [split proposal]"
    return prop, apps[-1], ""


# --- split -------------------------------------------------------------------

def started(obj, cs):
    names = labels_of(obj)
    if any(s in names for s in ("status: in progress", "status: in review", "status: done")):
        return True
    return any(body0(c).startswith("<!-- workflow:state v") for c in cs)


def existing_pieces(orig):
    """Map piece id → issue number for pieces already created from #orig."""
    found = {}
    for it in gh("repos/{owner}/{repo}/issues?state=all&per_page=100&sort=created&direction=desc",
                 paginate=True) or []:
        if it.get("pull_request"):
            continue
        for o, sid in SPLIT_KEY.findall(it.get("body") or ""):
            if int(o) == orig and sid not in found:
                found[sid] = it["number"]
    return found


def find_parent_created(orig):
    for it in gh("repos/{owner}/{repo}/issues?state=all&per_page=100&sort=created&direction=desc",
                 paginate=True) or []:
        if "<!-- workflow:split #%d parent -->" % orig in (it.get("body") or ""):
            return it["number"]
    return None


def milestone_number(title, apply):
    for m in gh("repos/{owner}/{repo}/milestones?state=all&per_page=100", paginate=True) or []:
        if m.get("title") == title:
            return m["number"]
    if not apply:
        return None
    return gh("repos/{owner}/{repo}/milestones", "POST", {"title": title})["number"]


def link_child(parent, child_obj):
    subs = gh("repos/{owner}/{repo}/issues/%d/sub_issues?per_page=100" % parent, paginate=True) or []
    if any(s.get("number") == child_obj["number"] for s in subs):
        return False
    gh("repos/{owner}/{repo}/issues/%d/sub_issues" % parent, "POST", {"sub_issue_id": child_obj["id"]})
    return True


def cmd_split(n, apply):
    orig = issue(n)
    cs = comments(n)
    prop, app, reason = proposal_state(n, cs)
    if prop is None:
        raise Fail(reason)
    head, pieces = parse(body0(prop))
    errs = validate(head, pieces)
    if errs:
        raise Fail("invalid [split proposal] (comment %s):\n  - %s" % (prop["id"], "\n  - ".join(errs)))
    if app is None:
        raise Fail(reason)
    kind = head["kind"].lower()
    outcome = head.get("outcome", "").strip()
    milestone = "" if none_value(head.get("milestone")) else head["milestone"].strip()
    is_started = started(orig, cs)
    reused = [p["existing"] for p in pieces if p["existing"]]
    if is_started and n not in reused:
        # Work already began on this issue: it must stay one of the pieces
        # (and, in an epic, a child of the new parent), never be left out.
        raise Fail("#%d has already started: list it as a piece (`### Sk — #%d`) in the proposal" % (n, n))
    if kind == "epic" and not is_started and n in reused:
        raise Fail("#%d becomes the epic's parent: it cannot also be one of its pieces" % n)
    print("proposal %s approved by comment %s" % (prop["id"], app["id"]))

    made = existing_pieces(n)
    parent = None
    if kind == "epic":
        if is_started:
            parent = find_parent_created(n)
            print("parent: %s" % ("#%d (created earlier)" % parent if parent
                                  else "new issue «%s» (#%d already started)" % (outcome, n)))
            if apply and parent is None:
                body = "%s\n\nEpic split from #%d.\n\n<!-- workflow:split #%d parent -->" % (outcome, n, n)
                parent = gh("repos/{owner}/{repo}/issues", "POST",
                            {"title": outcome, "body": body, "labels": [EPIC_LABEL]})["number"]
        else:
            parent = n
            print("parent: #%d (this issue)" % n)
            if apply:
                add_labels(n, [EPIC_LABEL])
                for name in labels_of(orig):
                    if name.startswith("effort/"):
                        remove_label(n, name)
    ms = None
    if milestone:
        ms = milestone_number(milestone, apply)
        print("milestone: «%s»%s" % (milestone, "" if ms or apply else " (new)"))

    numbers = {}
    for p in pieces:
        if p["existing"]:
            numbers[p["id"]] = p["existing"]
            print("%s: reuse #%d" % (p["id"], p["existing"]))
        elif p["id"] in made:
            numbers[p["id"]] = made[p["id"]]
            print("%s: #%d (created earlier)" % (p["id"], made[p["id"]]))
        else:
            print("%s: create «%s» %s %s%s" % (p["id"], p["title"], p["effort"], p["type"],
                                              " group %s" % p["group"] if p["group"] else ""))
    if not apply:
        return 0

    for p in pieces:
        if p["id"] in numbers:
            continue
        lines = []
        if kind == "epic":
            lines.append("Part of #%d — %s" % (parent, outcome))
        else:
            lines.append("Split from #%d." % n)
        lines.append("")
        lines.append("Effort at split: %s · Area: %s%s" % (p["effort"], p["area"],
                     " · Delivery group: %s" % p["group"] if p["group"] else ""))
        lines.append("")
        lines.append("<!-- workflow:split #%d %s -->" % (n, p["id"]))
        if parent:
            lines.append("<!-- workflow:parent #%d -->" % parent)
        inline = p["effort"] in ("E0", "E1") and p["plan"]
        labels = ["type/%s" % p["type"]]
        labels += ["effort/%s" % p["effort"], "status: ready"] if inline else ["status: backlog"]
        payload = {"title": p["title"], "body": "\n".join(lines), "labels": labels}
        if ms:
            payload["milestone"] = ms
        child = gh("repos/{owner}/{repo}/issues", "POST", payload)
        numbers[p["id"]] = child["number"]
        if inline:
            comment(child["number"],
                    "**Restatement**: %s\n\n**Effort**: %s — set in the approved split proposal "
                    "on #%d (%s).\n\n**%s**\n%s\n\n**Open questions**\nNone"
                    % (p["title"], p["effort"], n, p["id"],
                       "Guidance" if p["effort"] == "E0" else "Plan", p["plan"]))

    for p in pieces:
        num = numbers[p["id"]]
        obj = issue(num)
        if parent and num != parent:
            link_child(parent, obj)
        if ms and p["existing"] and not (obj.get("milestone") or {}).get("number"):
            gh("repos/{owner}/{repo}/issues/%d" % num, "PATCH", {"milestone": ms})
        for a in p["after"]:
            blocker = issue(numbers[a])
            deps = gh("repos/{owner}/{repo}/issues/%d/dependencies/blocked_by?per_page=100" % num,
                      paginate=True, allow_404=True) or []
            if not any(d.get("number") == blocker["number"] for d in deps):
                try:
                    gh("repos/{owner}/{repo}/issues/%d/dependencies/blocked_by" % num, "POST",
                       {"issue_id": blocker["id"]})
                except Fail as err:
                    warn("could not mark #%d blocked by #%d: %s" % (num, blocker["number"], err))

    groups = {}
    for p in pieces:
        if p["group"]:
            groups.setdefault(p["group"], []).append(numbers[p["id"]])
    for members in groups.values():
        primary = members[0]
        if group_members(primary)[1:] != members[1:]:
            comment(primary, "[delivery group] " + " ".join("#%d" % m for m in members))

    summary = "[split applied] proposal %s: %s" % (
        prop["id"], ", ".join("%s #%d" % (p["id"], numbers[p["id"]]) for p in pieces))
    if parent:
        summary += "; parent #%d" % parent
    if not any(body0(c) == summary for c in comments(n) if is_maint(c)):
        comment(n, summary)
    if kind == "several" and not is_started and orig.get("state") == "open":
        gh("repos/{owner}/{repo}/issues/%d" % n, "PATCH",
           {"state": "closed", "state_reason": "not_planned"})
    print(summary)
    return 0


# --- approval of a child -----------------------------------------------------

def cmd_approval(n):
    obj = issue(n)
    m = SPLIT_KEY.search(obj.get("body") or "")
    if not m:
        print("none: #%d was not created by a split" % n)
        return 0
    orig, sid = int(m.group(1)), m.group(2)
    prop, app, reason = proposal_state(orig)
    if app is None:
        print("none: %s" % reason)
        return 0
    head, pieces = parse(body0(prop))
    if validate(head, pieces):
        print("none: the approved proposal on #%d is invalid" % orig)
        return 0
    piece = next((p for p in pieces if p["id"] == sid), None)
    if piece is None or piece["effort"] not in ("E0", "E1") or not piece["plan"]:
        print("none: %s on #%d has no inline E0/E1 plan" % (sid, orig))
        return 0
    if ("effort/%s" % piece["effort"]) not in labels_of(obj):
        print("none: #%d no longer carries effort/%s" % (n, piece["effort"]))
        return 0
    # The approved proposal must be the one that was applied, and the plan
    # on the piece must be the plan that was approved (a revision that kept
    # the id but changed the plan needs the piece's own approval).
    applied = "[split applied] proposal %s:" % prop["id"]
    if not any(is_maint(c) and body0(c).startswith(applied) for c in comments(orig)):
        print("none: the approved proposal %s on #%d was not applied" % (prop["id"], orig))
        return 0
    plans = [c for c in comments(n) if is_maint(c) and body0(c).startswith("**Restatement**")]
    norm = lambda t: re.sub(r"\s+", " ", t).strip()
    # Exact match on the plan block (between **Plan**/**Guidance** and
    # **Open questions**): a revised plan that is a subset of the old one
    # must not pass.
    block = re.search(r"\n\*\*(?:Plan|Guidance)\*\*\n(.*?)\n\n\*\*Open questions\*\*",
                      body0(plans[-1]) if plans else "", re.S)
    if not block or norm(piece["plan"]) != norm(block.group(1)):
        print("none: the plan on #%d is not the plan approved for %s" % (n, sid))
        return 0
    print("approved %s %s" % (prop["id"], app["id"]))
    return 0


# --- delivery groups ---------------------------------------------------------

def group_members(n):
    groups = [c for c in comments(n) if is_maint(c) and body0(c).startswith("[delivery group]")]
    out = [n]
    if not groups:
        return out
    nums = [int(g) for g in re.findall(r"#(\d+)", body0(groups[-1]).splitlines()[0])]
    if nums[:1] != [n]:
        warn("[delivery group] on #%d does not start with #%d — ignored" % (n, n))
        return out
    for g in nums[1:GROUP_MAX]:
        if g not in out:
            out.append(g)
    return out


def cmd_group(n):
    for m in group_members(n):
        print(m)
    return 0


def branch_issue(branch):
    rest = branch.split("/", 1)[1] if "/" in branch else ""
    m = re.match(r"^(\d+)-", rest + "-")
    return int(m.group(1)) if m else None


def cmd_pr_issues(branch, body_file):
    n = branch_issue(branch)
    if n is None:
        return 0
    members = group_members(n)
    if body_file:
        with open(body_file, encoding="utf-8") as fh:
            closes = {int(x) for x in CLOSES_RE.findall(fh.read())}
        members = [members[0]] + [m for m in members[1:] if m in closes]
    for m in members:
        print(m)
    return 0


# --- epic status ---------------------------------------------------------------

def parent_of(obj):
    url = obj.get("parent_issue_url")
    if url:
        try:
            return int(url.rstrip("/").rsplit("/", 1)[1])
        except ValueError:
            pass
    m = PARENT_KEY.search(obj.get("body") or "")
    return int(m.group(1)) if m else None


def ts(value):
    try:
        return datetime.datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    except (TypeError, ValueError):
        return None


def closed_by_sync(par, cs):
    """True when the epic's current close is the one `sync` made: `sync`
    posts `[epic] all children done` and closes right after, so the close
    falls within two minutes after that record. A later close by hand (or
    a close with no record) is left alone."""
    closed = ts(par.get("closed_at"))
    if closed is None:
        return False
    # The record is written by the workflow (GITHUB_TOKEN → github-actions[bot],
    # author_association NONE) or by a maintainer's own token.
    done = [c for c in cs if (is_maint(c) or is_actions_bot(c))
            and body0(c).startswith("[epic] all children done")]
    if not done:
        return False
    made = ts(done[-1].get("created_at"))
    if not made or not made <= closed <= made + datetime.timedelta(seconds=120):
        return False
    # Only the current close cycle counts: a reopen after the record means
    # the record belongs to an earlier close, so this close was by hand.
    events = gh("repos/{owner}/{repo}/issues/%d/events?per_page=100" % par["number"],
                paginate=True) or []
    return not any(e.get("event") == "reopened" and (ts(e.get("created_at")) or made) > made
                   for e in events)


def cmd_sync(n):
    child = issue(n)
    if child.get("pull_request"):
        return 0
    p = parent_of(child)
    if p is None:
        return 0
    par = issue(p)
    if EPIC_LABEL not in labels_of(par):
        print("#%d's parent #%d is not a %s — nothing to do" % (n, p, EPIC_LABEL))
        return 0
    if not child.get("parent_issue_url"):
        if link_child(p, child):
            print("linked #%d under #%d" % (n, p))
    subs = gh("repos/{owner}/{repo}/issues/%d/sub_issues?per_page=100" % p, paginate=True) or []
    if not subs:
        return 0
    open_ = [s for s in subs if s.get("state") == "open"]
    plabels = labels_of(par)
    if not open_ and par.get("state") == "open":
        skipped = [s["number"] for s in subs if s.get("state_reason") == "not_planned"]
        note = "[epic] all children done — %s" % ", ".join("#%d" % s["number"] for s in subs)
        if skipped:
            note += " (not planned: %s)" % ", ".join("#%d" % x for x in skipped)
        comment(p, note)
        gh("repos/{owner}/{repo}/issues/%d" % p, "PATCH", {"state": "closed", "state_reason": "completed"})
        set_status(p, plabels, "status: done")
        board(p, "Done")
        print("closed epic #%d" % p)
        return 0
    if open_ and par.get("state") == "closed":
        if not closed_by_sync(par, comments(p)):
            print("epic #%d was closed by hand — left closed" % p)
            return 0
        gh("repos/{owner}/{repo}/issues/%d" % p, "PATCH", {"state": "open"})
        comment(p, "[epic] reopened — %s open again" % ", ".join("#%d" % s["number"] for s in open_))
        set_status(p, plabels, "status: in progress")
        board(p, "In Progress")
        print("reopened epic #%d" % p)
        return 0
    moving = any(s.get("state") == "closed"
                 or any(l in labels_of(s) for l in ("status: in progress", "status: in review", "status: done"))
                 for s in subs)
    if par.get("state") == "open" and moving and not any(
            l in plabels for l in ("status: in progress", "status: in review", "status: done")):
        set_status(p, plabels, "status: in progress")
        board(p, "In Progress")
        print("epic #%d in progress" % p)
    return 0


# --- main ----------------------------------------------------------------------

def usage():
    print("usage: epic.sh split <issue> [--apply] | approval <issue> | group <issue>"
          " | pr-issues <branch> [<body-file>] | sync <issue>", file=sys.stderr)
    return 2


def num(arg):
    if not re.match(r"^\d+$", arg or ""):
        raise SystemExit(usage())
    return int(arg)


def main(argv):
    if not argv:
        return usage()
    cmd, rest = argv[0], argv[1:]
    try:
        if cmd == "split" and len(rest) in (1, 2):
            if len(rest) == 2 and rest[1] != "--apply":
                return usage()
            return cmd_split(num(rest[0]), len(rest) == 2)
        if cmd == "approval" and len(rest) == 1:
            return cmd_approval(num(rest[0]))
        if cmd == "group" and len(rest) == 1:
            return cmd_group(num(rest[0]))
        if cmd == "pr-issues" and len(rest) in (1, 2):
            return cmd_pr_issues(rest[0], rest[1] if len(rest) == 2 else None)
        if cmd == "sync" and len(rest) == 1:
            return cmd_sync(num(rest[0]))
        return usage()
    except Fail as err:
        print("error: %s" % err, file=sys.stderr)
        return 1


sys.exit(main(sys.argv[1:]))
PY
