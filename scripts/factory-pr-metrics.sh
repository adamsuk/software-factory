#!/usr/bin/env bash
# Read-only factory pull request metrics for one UTC date window.
#
# Usage: scripts/factory-pr-metrics.sh --repo <owner/name> --since YYYY-MM-DD --until YYYY-MM-DD
#
# Exit 2: a flag is missing, or the repo or either date is invalid, or since
# is not strictly before until. No gh call and no stdout.
# Exit 7: a gh read failed, its output is not a JSON list, or a `gh pr list`
# result has 200 items (that request's cap, so the totals would be incomplete).
# No stdout. The issue-comment read below is paginated and is not capped at 200.
# --since is inclusive and --until is exclusive. Both dates are UTC midnights.
# gh calls: the two `gh pr list` reads below, and, when a pull request opened
# in the window has an issue-comment author who is not already a bot by the
# rules in the next paragraph, one batched `gh api --paginate` read of
# `/repos/{owner}/{name}/issues/comments?since={since}T00:00:00Z&per_page=100`.
# That read is not one request per comment. `gh pr list` returns each nested
# comment author as {"login": "..."} only, with no is_bot field and no [bot]
# suffix. The issue-comment read is the bot signal for that actor: `user.type`
# of Bot. REST logins for GitHub Apps usually end in [bot]; the `gh pr list`
# login does not, so the match drops a trailing [bot] and compares
# case-insensitively. A failed read, or a payload that is not a JSON list,
# exits 7 with no stdout.
# Station 08 matches two whole-line shapes: `api_equiv_usd:` then a
# non-negative number with at most two decimal places, and `attempt:` then
# `1`, `2`, or `3`.
#
# Time to first human review is for pull requests opened in the window
# (createdAt from --since inclusive to --until exclusive). Start is when the
# pull request was opened. The first human event is the earliest review
# (submittedAt) or issue comment (createdAt) by a non-bot user, at or after
# open. A user is a bot when any of these hold: GitHub marks them as a bot
# (author.is_bot is true, author.__typename is Bot, or author.type is Bot);
# their login ends with [bot], including coderabbitai[bot],
# software-factory-line[bot], dependabot[bot], github-actions[bot], and other
# GitHub Apps; the login, compared case-insensitively, is one of the bare
# known-bot names coderabbitai, dependabot, github-actions, and
# software-factory-line (with or without a [bot] suffix; the suffix form is
# already covered by the [bot] rule); or that login matches an issue-comment
# actor whose user.type is Bot (same case-insensitive match, trailing [bot]
# ignored). gh pr list returns the known bots as {"login": "coderabbitai"}
# with no is_bot field and no [bot] suffix, and returns any other GitHub App
# the same way. Both shapes are still bots. is_bot false does not make a
# [bot] login, a known bare login, or a looked-up Bot human. The looked-up
# Bot login applies to reviews and issue comments. That rule is implemented
# once, in scripts/author_is_bot.py, which scripts/pr-status.sh imports too.
# Human reviews and human issue comments both count. Pull requests with no
# human review or comment are omitted from the median and counted separately.
# The median is hours to one decimal place.
# The 75th percentile is the nearest-rank value of that same sample. Sort the
# durations and take the value at rank ceil(0.75 × n), counting from 1. With
# 1 pull request that rank is 1, so the percentile is the only value (the
# same figure as the median). With 2 pull requests that rank is 2, so the
# percentile is the slower of the two (the median of two is their mean). An
# empty sample prints n/a. Hours use the same half-up rounding to one decimal
# place as the median.
# "time to first human review over 24h" counts durations in that sample that
# are strictly greater than 24 hours. A wait of exactly 24 hours is not
# counted. Omitted pull requests (no human review or comment) are not in this
# count. The comparison uses the unrounded duration, so one second over 24
# hours counts even when both print as 24.0 hours.
#
# The same three figures (median, p75, over 24h) and the sample size are also
# printed per author kind: "agent" rows for pull requests whose author is a bot
# by the rule above (a [bot] login or a GitHub App), "human" rows for the rest.
# A pull request with no author field counts as human. The overall rows stay.
#
# Wait and review split. Wait is open to the first human event (the same
# duration as the overall time to first human review). Time in review is the
# first human event to the first human APPROVED or CHANGES_REQUESTED review.
# Pull requests with no such decision are omitted from the review sample only.
# A decision that precedes the first human event (cannot happen with the same
# data) is clamped to zero. Both use the human rule above, so bots never count.
set -euo pipefail

export LC_ALL=C

repo=""
since=""
until=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo|--since|--until)
      [[ $# -ge 2 ]] || exit 2
      case "$1" in
        --repo)
          [[ -z "$repo" ]] || exit 2
          repo=$2
          ;;
        --since)
          [[ -z "$since" ]] || exit 2
          since=$2
          ;;
        --until)
          [[ -z "$until" ]] || exit 2
          until=$2
          ;;
      esac
      shift 2
      ;;
    *)
      exit 2
      ;;
  esac
done

[[ -n "$repo" && -n "$since" && -n "$until" ]] || exit 2
[[ "$repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] || exit 2

# YYYY-MM-DD, and GNU date prints that same day back. Rejects 2026-02-31.
valid_utc_date() {
  local raw=$1
  local back
  [[ "$raw" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  back=$(date -u -d "$raw" +%Y-%m-%d 2>/dev/null) || return 1
  [[ "$back" == "$raw" ]]
}

valid_utc_date "$since" || exit 2
valid_utc_date "$until" || exit 2
# LC_ALL=C makes this a byte compare. Valid ISO dates sort in calendar order.
[[ "$since" < "$until" ]] || exit 2

# 0 when stdin is a JSON list shorter than the 200-item gh cap.
require_short_list() {
  local cap_status=0
  python3 -c 'import json, sys
try:
    data = json.load(sys.stdin)
except Exception:
    raise SystemExit(3)
if not isinstance(data, list) or len(data) >= 200:
    raise SystemExit(3)
' <"$1" || cap_status=$?
  [[ "$cap_status" -eq 0 ]]
}

all_file=$(mktemp)
open_file=$(mktemp)
trap 'rm -f "$all_file" "$open_file"' EXIT

if ! gh pr list \
  --repo "$repo" \
  --state all \
  --limit 200 \
  --search "updated:>=${since}" \
  --json number,body,state,headRefName,updatedAt,reviews,createdAt,comments,author \
  >"$all_file" 2>/dev/null; then
  exit 7
fi

require_short_list "$all_file" || exit 7

if ! gh pr list \
  --repo "$repo" \
  --state open \
  --limit 200 \
  --json number,headRefName \
  >"$open_file" 2>/dev/null; then
  exit 7
fi

require_short_list "$open_file" || exit 7

# When an in-window issue comment still looks human, the python below makes
# one batched `gh api --paginate` read of issue comments for user.type.
# A failed read exits 7, the same as the two reads above.
scripts_dir=${BASH_SOURCE[0]%/*}
case "$scripts_dir" in
  /*) ;;
  *) scripts_dir=$PWD/$scripts_dir ;;
esac

python3 - "$all_file" "$open_file" "$repo" "$since" "$until" "$scripts_dir" << 'PY' || exit 7
import json
import re
import subprocess
import sys
from datetime import datetime, timezone
from decimal import Decimal, ROUND_HALF_UP

all_path, open_path, repo, since, until, scripts_dir = sys.argv[1:7]
sys.path.insert(0, scripts_dir)
from author_is_bot import author_is_bot, login_key

COST_RE = re.compile(r"^api_equiv_usd: ([0-9]+)(?:\.([0-9]{1,2}))?$")
ATTEMPT_RE = re.compile(r"^attempt: ([123])$")
TESTS_PASS = "tests: pass"
REVIEW_STATES = {"APPROVED", "CHANGES_REQUESTED", "COMMENTED"}
INSTANT_RE = re.compile(
    r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T"
    r"[0-9]{2}:[0-9]{2}:[0-9]{2}"
    r"(?:\.[0-9]+)?"
    r"(?:Z|[+-][0-9]{2}:[0-9]{2})$"
)


def utc_midnight(iso_day):
    return datetime(
        int(iso_day[0:4]),
        int(iso_day[5:7]),
        int(iso_day[8:10]),
        tzinfo=timezone.utc,
    )


since_dt = utc_midnight(since)
until_dt = utc_midnight(until)


def parse_instant(value):
    if not isinstance(value, str) or INSTANT_RE.fullmatch(value) is None:
        return None
    text = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    return parsed.astimezone(timezone.utc)


def in_window(instant):
    return instant is not None and since_dt <= instant < until_dt


# Normalized logins whose issue-comment user.type is Bot.
LOOKED_UP_BOTS = set()


def first_human_at(pr, opened):
    best = None

    def consider(instant):
        nonlocal best
        if instant is None or instant < opened:
            return
        if best is None or instant < best:
            best = instant

    reviews = pr.get("reviews")
    if isinstance(reviews, list):
        for review in reviews:
            if not isinstance(review, dict):
                continue
            if author_is_bot(review.get("author"), LOOKED_UP_BOTS):
                continue
            consider(parse_instant(review.get("submittedAt")))
    comments = pr.get("comments")
    if isinstance(comments, list):
        for comment in comments:
            if not isinstance(comment, dict):
                continue
            if author_is_bot(comment.get("author"), LOOKED_UP_BOTS):
                continue
            consider(parse_instant(comment.get("createdAt")))
    return best


def first_decision_at(pr, opened):
    # Earliest non-bot APPROVED or CHANGES_REQUESTED review at or after open.
    best = None
    reviews = pr.get("reviews")
    if not isinstance(reviews, list):
        return None
    for review in reviews:
        if not isinstance(review, dict):
            continue
        if review.get("state") not in ("APPROVED", "CHANGES_REQUESTED"):
            continue
        if author_is_bot(review.get("author"), LOOKED_UP_BOTS):
            continue
        instant = parse_instant(review.get("submittedAt"))
        if instant is None or instant < opened:
            continue
        if best is None or instant < best:
            best = instant
    return best


def pr_is_agent_authored(pr):
    author = pr.get("author")
    if not isinstance(author, dict):
        return False
    return author_is_bot(author, LOOKED_UP_BOTS)


def seconds_between(start, end):
    delta = end - start
    micros = (
        delta.days * 86400 * 1_000_000
        + delta.seconds * 1_000_000
        + delta.microseconds
    )
    return Decimal(micros) / Decimal(1_000_000)


def format_hours_1dp(seconds):
    hours = seconds / Decimal(3600)
    rounded = hours.quantize(Decimal("0.1"), rounding=ROUND_HALF_UP)
    return f"{rounded:.1f}"


def format_median_hours(samples):
    if not samples:
        return "n/a"
    ordered = sorted(samples)
    count = len(ordered)
    if count % 2 == 1:
        mid = ordered[count // 2]
    else:
        mid = (ordered[count // 2 - 1] + ordered[count // 2]) / Decimal(2)
    return format_hours_1dp(mid)


def format_p75_hours(samples):
    # Nearest rank, 1-based ceil(0.75 * n): (3n + 3) // 4.
    # n=1 -> the only value. n=2 -> the slower of the two.
    if not samples:
        return "n/a"
    ordered = sorted(samples)
    rank = (3 * len(ordered) + 3) // 4
    return format_hours_1dp(ordered[rank - 1])


def count_over_24h(samples):
    # Strictly over 24 hours. Exactly 86400 seconds is not counted.
    limit = Decimal(24 * 3600)
    return sum(1 for sample in samples if sample > limit)


def iter_lines(body):
    if not isinstance(body, str):
        return
    for raw in body.split("\n"):
        if raw.endswith("\r"):
            raw = raw[:-1]
        yield raw


def to_cents(whole, frac):
    cents = int(whole) * 100
    if frac is None:
        return cents
    if len(frac) == 1:
        return cents + int(frac) * 10
    return cents + int(frac)


def format_cents(cents):
    return f"{cents // 100}.{cents % 100:02d}"


def unresolved_comment_author(prs):
    # An in-window issue-comment author the rules above do not already call a
    # bot. gh pr list has no bot flag for that login, so it needs user.type.
    for pr in prs:
        if not isinstance(pr, dict):
            continue
        opened = parse_instant(pr.get("createdAt"))
        if not in_window(opened):
            continue
        comments = pr.get("comments")
        if not isinstance(comments, list):
            continue
        for comment in comments:
            if not isinstance(comment, dict):
                continue
            if not author_is_bot(comment.get("author"), LOOKED_UP_BOTS):
                return True
    return False


def load_issue_comment_bot_logins(prs):
    if not unresolved_comment_author(prs):
        return set()
    owner, name = repo.split("/", 1)
    endpoint = (
        f"/repos/{owner}/{name}/issues/comments"
        f"?since={since}T00:00:00Z&per_page=100"
    )
    try:
        proc = subprocess.run(
            ["gh", "api", "--paginate", endpoint],
            check=False,
            capture_output=True,
            stdin=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
        )
    except (OSError, UnicodeError):
        raise SystemExit(7)
    if proc.returncode != 0:
        raise SystemExit(7)
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError:
        raise SystemExit(7)
    if not isinstance(payload, list):
        raise SystemExit(7)
    found = set()
    for item in payload:
        if not isinstance(item, dict):
            continue
        user = item.get("user")
        if not isinstance(user, dict) or user.get("type") != "Bot":
            continue
        key = login_key(user.get("login"))
        if key is not None:
            found.add(key)
    return found


def main():
    with open(all_path, encoding="utf-8") as handle:
        kept_source = json.load(handle)
    with open(open_path, encoding="utf-8") as handle:
        open_source = json.load(handle)
    if not isinstance(kept_source, list) or not isinstance(open_source, list):
        raise SystemExit(7)

    LOOKED_UP_BOTS.update(load_issue_comment_bot_logins(kept_source))

    total_cents = 0
    scored = 0
    green = 0
    fix_attempts = 0
    review_rounds = 0

    for pr in kept_source:
        if not isinstance(pr, dict):
            continue
        if not in_window(parse_instant(pr.get("updatedAt"))):
            continue
        got_cost = False
        got_attempt = False
        got_tests = False
        attempt_n = None
        passed = False
        for line in iter_lines(pr.get("body")):
            if not got_cost:
                matched = COST_RE.fullmatch(line)
                if matched is not None:
                    total_cents += to_cents(matched.group(1), matched.group(2))
                    got_cost = True
            if not got_attempt:
                matched = ATTEMPT_RE.fullmatch(line)
                if matched is not None:
                    attempt_n = int(matched.group(1))
                    got_attempt = True
            if not got_tests and line == TESTS_PASS:
                passed = True
                got_tests = True
        if got_attempt:
            scored += 1
            fix_attempts += attempt_n - 1
            if attempt_n == 1 and passed:
                green += 1
        reviews = pr.get("reviews")
        if not isinstance(reviews, list):
            continue
        for review in reviews:
            if not isinstance(review, dict):
                continue
            if review.get("state") not in REVIEW_STATES:
                continue
            if in_window(parse_instant(review.get("submittedAt"))):
                review_rounds += 1

    open_agent = 0
    for pr in open_source:
        if not isinstance(pr, dict):
            continue
        name = pr.get("headRefName")
        if isinstance(name, str) and name.startswith("factory/"):
            open_agent += 1

    ttfr_seconds = []
    ttfr_omitted = 0
    by_kind = {"agent": [], "human": []}
    omitted_kind = {"agent": 0, "human": 0}
    review_seconds = []
    for pr in kept_source:
        if not isinstance(pr, dict):
            continue
        opened = parse_instant(pr.get("createdAt"))
        if not in_window(opened):
            continue
        kind = "agent" if pr_is_agent_authored(pr) else "human"
        first = first_human_at(pr, opened)
        if first is None:
            ttfr_omitted += 1
            omitted_kind[kind] += 1
            continue
        wait = seconds_between(opened, first)
        ttfr_seconds.append(wait)
        by_kind[kind].append(wait)
        decision = first_decision_at(pr, opened)
        if decision is not None:
            review_seconds.append(max(seconds_between(first, decision), Decimal(0)))

    kind_rows = ""
    for kind in ("agent", "human"):
        samples = by_kind[kind]
        label = f"time to first human review {kind}"
        kind_rows += (
            f"| {label} hours | {format_median_hours(samples)} |\n"
            f"| {label} p75 hours | {format_p75_hours(samples)} |\n"
            f"| {label} over 24h | {count_over_24h(samples)} |\n"
            f"| {label} sample | {len(samples)} |\n"
            f"| {label} omitted | {omitted_kind[kind]} |\n"
        )
    split_rows = (
        f"| wait before human pickup hours | {format_median_hours(ttfr_seconds)} |\n"
        f"| wait before human pickup p75 hours | {format_p75_hours(ttfr_seconds)} |\n"
        f"| wait before human pickup over 24h | {count_over_24h(ttfr_seconds)} |\n"
        f"| time in human review hours | {format_median_hours(review_seconds)} |\n"
        f"| time in human review p75 hours | {format_p75_hours(review_seconds)} |\n"
        f"| time in human review sample | {len(review_seconds)} |\n"
    )

    if scored == 0:
        first_green = "n/a"
    else:
        first_green = f"{green}/{scored}"

    sys.stdout.write(
        "# Factory pull request metrics\n"
        f"repo: {repo}\n"
        f"since: {since}\n"
        f"until: {until}\n"
        "\n"
        "| metric | value |\n"
        "| --- | --- |\n"
        f"| grok cost usd | {format_cents(total_cents)} |\n"
        f"| first-time-green | {first_green} |\n"
        f"| fix attempts | {fix_attempts} |\n"
        f"| review rounds | {review_rounds} |\n"
        f"| open agent prs | {open_agent} |\n"
        f"| time to first human review hours | {format_median_hours(ttfr_seconds)} |\n"
        f"| time to first human review p75 hours | {format_p75_hours(ttfr_seconds)} |\n"
        f"| time to first human review over 24h | {count_over_24h(ttfr_seconds)} |\n"
        f"| time to first human review sample | {len(ttfr_seconds)} |\n"
        f"| time to first human review omitted | {ttfr_omitted} |\n"
        + kind_rows
        + split_rows
    )


try:
    main()
except SystemExit:
    raise
except Exception:
    raise SystemExit(7)
PY
