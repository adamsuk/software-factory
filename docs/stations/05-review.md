# Station 05 Review

Station 05 (Review) is where a PR that has green required checks gets one
independent review and a verdict. This page states the owner, input, output,
labels, depth rule and definition of done in one place, and links to the
briefs and scripts rather than copying them. The detail lives in the
[reviewer brief](../../agents/roles/reviewer.md), the
[foreman brief](../../agents/roles/foreman.md) and
[AGENTS.md](../../AGENTS.md).

## Owner

- **Owning bot:** PR Reviewer ([`agents/roles/reviewer.md`](../../agents/roles/reviewer.md)).
- **Named approver:** the maintainer (the repo owner, or the login in
  `FACTORY_APPROVER_LOGIN` when set). PASS on a protected PR, ESCALATE and
  L/XL changes go to them
  ([AGENTS.md section 10.4](../../AGENTS.md#10-review-and-fix-rules-2026-10-27)).

## Input

A PR whose linked issue is labelled `factory:review` (the label sits on the
issue, not the PR), with required checks green. The foreman moves
`factory:gate` to `factory:review` when checks pass
([AGENTS.md section 9](../../AGENTS.md#9-status-labels-43)).

## Output

| Verdict | Label moved to | Notes |
| --- | --- | --- |
| PASS, no protected path, not `size/L` or `size/XL`, no open should-fix | `factory:merge` | Merges only if every [section 6](../../AGENTS.md#6-merging) condition holds. |
| FIX | `factory:building` | The foreman bumps `attempt` (1 to 2, 2 to 3) and reruns; at most 3 attempts ([section 4](../../AGENTS.md#4-fix-loop-at-most-3-attempts-18), [foreman brief](../../agents/roles/foreman.md)). |
| ESCALATE (including any L/XL change), or PASS on a protected path | `factory:blocked` | A comment says why and that the maintainer must act. |

An issue carries exactly one `factory:*` label at a time.

## Depth rule

- `size/L` and `size/XL` PRs (or, with no size label, over 200 changed lines)
  get a CodeRabbit review of each head first. Smaller PRs do not get
  CodeRabbit; the independent review is the only review and covers the fixed
  checklist in section 10.4.
- L/XL changes and protected paths go to the maintainer, never to an
  automatic merge.
- Every PR head gets one independent review. The wait for the bot is
  [`scripts/wait-for-review-bot.sh`](../../scripts/wait-for-review-bot.sh).
- **Open-PR cap:** the foreman's Pick step allows at most 2 open agent PRs per
  repo, so review capacity is not flooded
  ([foreman brief](../../agents/roles/foreman.md)).

## Success metrics

| Metric | Script |
| --- | --- |
| Time to first review | [`scripts/factory-pr-metrics.sh`](../../scripts/factory-pr-metrics.sh): median and 75th percentile of time to first **human** review or comment, per repo and date window. Bot reviews are not counted, so it does not measure the PR Reviewer's own latency. |
| Review rounds per PR | [`scripts/factory-delivery-metrics.sh`](../../scripts/factory-delivery-metrics.sh) with `--pr-rework`: mean rework rounds (`CHANGES_REQUESTED` reviews or fix commits) over `factory/<issue>-*` PRs. |
| Review-bot comment acceptance rate | [`scripts/review-bot-metrics.sh`](../../scripts/review-bot-metrics.sh): resolved over total CodeRabbit review threads on the last N closed or merged PRs. |

No script yet measures the PR Reviewer's own time to first review. The first
row is the closest existing measure. Each script is read-only; read its header
for flags and exit codes.

## Definition of done

A PR leaves station 05 when CI is green and the verdict on the current head
is PASS, with no unresolved should-fix items (and, on a size/L or size/XL PR,
a CodeRabbit review of that head). The issue then carries `factory:merge`, or
`factory:blocked` with the reason and the person who must act, or has gone
back to `factory:building` on a FIX. Nothing is merged by this station unless
[section 6](../../AGENTS.md#6-merging) allows it.
