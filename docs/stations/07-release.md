# Station 07 release

Station 07 (Release) ships work that has merged. There is no release bot yet,
so the approver is Scott (the maintainer). This note is the procedure; it does
not create environments or change any workflow. Parent issue: #49.

## Input

An issue labelled `factory:release` (merged, waiting to ship). Who sets each
`factory:*` label is in [AGENTS.md section 9](../../AGENTS.md#9-status-labels-43).
Labels record state only; they never grant approval.

## Procedure

1. Take the `factory:release` issue and find the merged PR's deploy workflow and
   its production environment in the target repo.
2. Scott approves the production deployment (the environment's required-reviewer
   step). No agent approves it.
3. Record the approval in a comment on the issue with three facts:
   - **approver:** who approved (Scott),
   - **environment name:** the `environment:` name on the deploy job,
   - **deployment id:** the GitHub deployment id for that run.
4. When the deploy succeeds, hand on a `factory:done` candidate to
   [station 08 Observe](https://github.com/adamsuk/software-factory/issues/50).
   Station 08 owns observing the result and the final `factory:done`.

## Failure

If the approval is refused or times out, or the deploy fails, move the issue
from `factory:release` to `factory:blocked` and comment with **why** it failed
(check, run or approval step) and **who must act** (usually Scott). Nobody
moves it out of `factory:blocked` until that ask is answered. To undo a bad
deploy, follow the
[rollback runbook](../runbooks/rollback-pages-and-workers.md).

## Related

- Rollback steps: [rollback-pages-and-workers.md](../runbooks/rollback-pages-and-workers.md).
- Per-repo gate work (environments, reviewers, branch policy) stays on its own
  issues under #49 and is not repeated here.
