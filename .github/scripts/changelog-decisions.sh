#!/usr/bin/env bash
# CORE: agnostic
# changelog-decisions.sh — harvest `[decision log]` comments for CHANGELOG.md.
#
# Called by generate-changelog.yml on every push to `develop`. Looks at the
# last 30 PRs merged into `develop` and reads the comments of each PR and of
# the issues its body closes (`Closes #N`). It starts from merged PRs, not
# from commit subjects, so the merge method does not matter; and it ignores
# the changelog's date cut-off, so a comment posted after the merge (or
# missed by a failed API call) is picked up on a later push.
#
# Usage (from the repo root):
#   bash .github/scripts/changelog-decisions.sh [<changelog>]   # default CHANGELOG.md
#
# Prints one line per decision that the changelog does not have yet, oldest
# PR first:
#   <merge date>|decision(<area>): <text> (#<PR>)
#
# Only comments that start with `[decision log]` and were written by an
# OWNER, MEMBER or COLLABORATOR count; a plain `[decision]` never does.
# Comment text is data: it is read from the API by Python and printed as one
# sanitized line, never interpolated into shell or code.
#
# An API failure prints a `::warning::` on stderr and the run goes on with
# what could be read; the exit code stays 0. Needs `gh` (authenticated) and
# `python3`.
set -euo pipefail

exec python3 - "${1:-CHANGELOG.md}" <<'PY'
import itertools
import json
import pathlib
import re
import subprocess
import sys
import unicodedata

BASE = "develop"
WINDOW = 30      # merged PRs revisited on every run
PAGE = 100
MARKER = "[decision log]"
TRUSTED = {"OWNER", "MEMBER", "COLLABORATOR"}

KEYWORD = r"(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)"
CLOSES_RE = re.compile(r"\b" + KEYWORD + r":?\s+#(\d+)\b", re.I)
# A closing keyword (or several) in front of anything GitHub reads as an
# issue reference: #1, owner/repo#1, GH-1 or an issue/PR URL.
KEYWORD_REF_RE = re.compile(
    r"\b(?:" + KEYWORD + r"\b:?\s*)+"
    r"(?=(?:[\w.-]+/[\w.-]+)?#\d|GH-\d|https?://\S+/(?:issues|pull)/\d)",
    re.I)
LOGGED_RE = re.compile(r"^- (decision\(.*\): .*) \(#\d+\)\s*$")


def warn(msg):
    print("::warning::changelog-decisions: " + " ".join(msg.split()), file=sys.stderr)


def api(path, paginate=False):
    """All items of a list endpoint, or None (with a warning) on failure."""
    cmd = ["gh", "api", path] + (["--paginate"] if paginate else [])
    try:
        run = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
        if run.returncode != 0:
            raise RuntimeError(run.stderr.decode("utf-8", "replace")[:200] or "gh failed")
        # --paginate may print one JSON array per page: combine them.
        text, items, pos = run.stdout.decode("utf-8", "replace"), [], 0
        decoder = json.JSONDecoder()
        while text[pos:].strip():
            pos += len(text[pos:]) - len(text[pos:].lstrip())
            page, pos = decoder.raw_decode(text, pos)
            if not isinstance(page, list):
                raise ValueError("unexpected response")
            items.extend(page)
        return items
    except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as err:
        warn("could not read %s: %s" % (path.split("?")[0], err))
        return None


def merged_prs():
    """The last WINDOW PRs merged into BASE, oldest merge first."""
    merged = {}
    for page in itertools.count(1):
        # The API cannot sort by merge date. A merge updates the PR, so
        # updated_at >= merged_at: once a page reaches PRs last updated
        # before the oldest merge we keep, no later page can hold a newer one.
        prs = api("repos/{owner}/{repo}/pulls?state=closed&base=%s&sort=updated"
                  "&direction=desc&per_page=%d&page=%d" % (BASE, PAGE, page))
        if prs is None:
            break
        for pr in prs:
            if pr.get("merged_at"):
                merged[pr["number"]] = pr
        newest = sorted(merged.values(), key=lambda p: p["merged_at"], reverse=True)[:WINDOW]
        if len(prs) < PAGE or (len(newest) == WINDOW
                               and newest[-1]["merged_at"] > prs[-1]["updated_at"]):
            break
    return sorted(merged.values(), key=lambda p: (p["merged_at"], p["number"]))[-WINDOW:]


def closed_issues(body):
    text = re.sub(r"<!--.*?-->", "", body or "", flags=re.S)
    return list(dict.fromkeys(int(n) for n in CLOSES_RE.findall(text)))


def safe_line(text):
    """One line of plain text: no control characters, HTML, mentions or
    closing keywords."""
    out = []
    for ch in text:
        cat = unicodedata.category(ch)
        if cat in ("Cc", "Zl", "Zp"):
            out.append(" ")
        elif cat not in ("Cf", "Cs"):
            out.append(ch)
    line = " ".join("".join(out).split())
    line = KEYWORD_REF_RE.sub("", line)
    line = line.replace("<", "&lt;").replace(">", "&gt;")
    # A zero-width space keeps the text readable and breaks the mention.
    return re.sub(r"@(?=\w)", "@​", line)


def entry(comment):
    """`decision(<area>): <text>` for a valid comment, else None."""
    body = comment.get("body") or ""
    if not body.startswith(MARKER) or comment.get("author_association") not in TRUSTED:
        return None
    first = (body[len(MARKER):].splitlines() or [""])[0]
    line = safe_line(first)
    if not line:
        warn("a %s comment has no text on its first line; skipped" % MARKER)
        return None
    match = re.match(r"([^:]+):(?!//)\s*(.+)$", line)
    area, text = (match.group(1).strip(), match.group(2)) if match else ("general", line)
    return "decision(%s): %s" % (area, text)


def main():
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    changelog = pathlib.Path(sys.argv[1])
    seen = set()
    if changelog.exists():
        for line in changelog.read_text(encoding="utf-8", errors="replace").splitlines():
            match = LOGGED_RE.match(line)
            if match:
                seen.add(match.group(1))

    threads = {}  # an issue shared by several PRs is read once
    for pr in merged_prs():
        for number in [pr["number"]] + closed_issues(pr.get("body")):
            if number not in threads:
                threads[number] = api(
                    "repos/{owner}/{repo}/issues/%d/comments?per_page=%d" % (number, PAGE),
                    paginate=True) or []
            for comment in threads[number]:
                item = entry(comment)
                if item and item not in seen:
                    seen.add(item)
                    print("%s|%s (#%d)" % (pr["merged_at"][:10], item, pr["number"]))


main()
PY
