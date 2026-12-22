#!/usr/bin/env bash
# Deterministic CHANGELOG.md three-way merge for the watcher (#705). No model.
#
#   changelog-merge.sh BASE PR MAIN [TODAY]  > merged
#
# BASE is the merge base's CHANGELOG.md, PR the pull request's, MAIN the base
# branch's. The result is MAIN plus the lines PR added relative to BASE.
# A new `## ` section from the PR goes above MAIN's newest section, re-dated to
# TODAY (YYYY-MM-DD, default today in Europe/London); if MAIN already has a
# bare `## TODAY` section, the PR's `###` subsections merge into it. Lines added
# inside an existing section go to the same `##`/`###` heading in MAIN.
# Exit 0 with the merge on stdout. Exit 2 with a reason on stderr, printing
# nothing, when PR changes or removes a BASE line, or an addition cannot be
# placed. Exit 64 on bad usage.
set -euo pipefail

if (( $# < 3 || $# > 4 )); then
  echo "usage: changelog-merge.sh BASE PR MAIN [TODAY]" >&2
  exit 64
fi
today=${4:-$(TZ=Europe/London date +%F)}

exec python3 -I - "$1" "$2" "$3" "$today" <<'PY'
import difflib
import re
import sys

base_p, pr_p, main_p, today = sys.argv[1:5]


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read().split("\n")


def refuse(msg):
    sys.stderr.write("refuse: %s\n" % msg)
    sys.exit(2)


B, P, M = read(base_p), read(pr_p), read(main_p)
H2, H3 = "## ", "### "

sm = difflib.SequenceMatcher(None, B, P, autojunk=False)
added = set()
for tag, i1, i2, j1, j2 in sm.get_opcodes():
    if tag == "equal":
        continue
    if tag != "insert":
        refuse("PR changes or removes existing CHANGELOG lines")
    added.update(range(j1, j2))
if not added:
    refuse("PR adds no CHANGELOG lines")

# Walk PR: collect additions as new sections or additions inside a section.
new_sections = []  # list of lists of lines (heading first)
sec_adds = []      # list of [sec_heading, sub_heading_or_None, lines]
sec = sub = None
cur = None         # list receiving added lines
cur_new = False
for idx, line in enumerate(P):
    is_add = idx in added
    if line.startswith(H2) and not line.startswith("### "):
        sec, sub, cur = line, None, None
        cur_new = is_add
        if is_add:
            cur = []
            new_sections.append(cur)
            cur.append(line)
        continue
    if line.startswith(H3):
        sub = line
        if is_add and not cur_new:
            cur = [line]
            sec_adds.append([sec, sub, cur])
        elif is_add and cur_new:
            cur.append(line)
        else:
            cur = None
        continue
    if not is_add:
        if cur_new and line.strip() != "":
            refuse("PR edits inside a section it did not add")
        if not cur_new:
            cur = None
        continue
    if cur_new:
        cur.append(line)
    else:
        if sec is None and line.strip() == "":
            continue
        if sec is None:
            refuse("added line before the first section")
        if cur is None:
            cur = []
            sec_adds.append([sec, sub, cur])
        cur.append(line)


def trim(lines):
    lines = list(lines)
    while lines and lines[0].strip() == "":
        lines.pop(0)
    while lines and lines[-1].strip() == "":
        lines.pop()
    return lines


def sec_range(out, heading):
    for i, l in enumerate(out):
        if l == heading:
            j = i + 1
            while j < len(out) and not (out[j].startswith(H2) and not out[j].startswith(H3)):
                j += 1
            return i, j
    return None


def content_end(out, a, b):
    # index just after the last non-blank line in [a, b)
    k = b
    while k > a and out[k - 1].strip() == "":
        k -= 1
    return k


def place(out, heading, sub, lines):
    r = sec_range(out, heading)
    if r is None:
        refuse("heading %r not found on the base branch" % heading)
    a, b = r
    if sub is not None and lines and lines[0] == sub:
        lines = lines[1:]
    lines = trim(lines)
    if not lines:
        return
    if sub is None:
        # preamble: before the first ### of the section
        e = b
        for k in range(a + 1, b):
            if out[k].startswith(H3):
                e = k
                break
        k = content_end(out, a + 1, e)
        if k == a + 1:
            out[k:k] = [""] + lines
        else:
            out[k:k] = lines
        return
    for k in range(a + 1, b):
        if out[k] == sub:
            e = b
            for m in range(k + 1, b):
                if out[m].startswith(H3):
                    e = m
                    break
            p = content_end(out, k + 1, e)
            out[p:p] = lines
            return
    p = content_end(out, a + 1, b)
    out[p:p] = ["", sub, ""] + lines


def redate(heading):
    return re.sub(r"\d{4}-\d{2}-\d{2}", today, heading, count=1)


out = list(M)
# Trailing newline handling: keep the final empty element last.
tail = out[-1] == ""
if tail:
    out.pop()

for s, sub, lines in sec_adds:
    place(out, s, sub, lines)

top_blocks = []
for blk in new_sections:
    head = redate(blk[0])
    body = blk[1:]
    if head == H2 + today and sec_range(out, head) is not None:
        cur_sub = None
        group = []
        groups = []
        for l in body:
            if l.startswith(H3):
                groups.append((cur_sub, group))
                cur_sub, group = l, [l]
            else:
                group.append(l)
        groups.append((cur_sub, group))
        for s, g in groups:
            place(out, head, s, g)
    else:
        top_blocks.append([head] + body)

if top_blocks:
    first = next((i for i, l in enumerate(out) if l.startswith(H2) and not l.startswith(H3)), len(out))
    ins = []
    for blk in top_blocks:
        ins.extend(trim(blk[:1]) + [""] + trim(blk[1:]) + [""] if len(blk) > 1 else [blk[0], ""])
    if first == len(out):
        # no existing section: append after the current content
        k = content_end(out, 0, len(out))
        out[k:k] = [""] + ins[:-1] if k else ins[:-1]
    else:
        out[first:first] = ins

if tail:
    out.append("")
sys.stdout.write("\n".join(out))
PY
