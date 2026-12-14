# Station 06 artifact

Station 06 (Artifact) turns a merged change into one sealed, verifiable
artifact. This note is the written contract: who owns it, what goes in, what
comes out, and how a person checks it is done. It changes no workflow. Parent
epic: #48. Station 07 ([release](07-release.md)) takes what this station seals.

## Owner

The factory's CI workflows. There is no Artifact bot and no agent builds or
signs an artifact by hand. The workflow that builds it lives in the repo being
shipped and runs under that repo's own `GITHUB_TOKEN`. Agents never mint tokens
for it (AGENTS.md section 7).

## Input

A merged pull request. The issue goes `factory:merge` (approved, waiting to
merge) and then the PR is merged. Who sets each `factory:*` label is in
[AGENTS.md section 9](../../AGENTS.md#9-status-labels-43). Labels record state
only; a merge still needs every section 6 condition.

## Output

One sealed artifact for the merged commit:

- a **version** (a tag such as `v0.2.0`, or the commit sha) and a **digest**
  (sha256 of the archive or image),
- an **attestation** of its build provenance, stored on GitHub for that digest,
- **promoted, not rebuilt:** later stages (release, deploy) take that same
  digest. They never build it again,
- `factory:release` on the issue (merged, waiting to ship), set by whoever
  merges.

## Definition of done

Each check is one a person can run. `<owner>/<repo>` is the repo being shipped,
`<artifact>` is the file (or `oci://<image>@<digest>` for an image).

1. **The artifact is attested and verifies:**
   `gh attestation verify <artifact> --repo <owner>/<repo>` exits 0.
2. **It has a version and a digest:** `sha256sum <artifact>` prints the digest
   the attestation names, and the release or tag carries the version.
3. **One build per push to main:** the workflow's runs for one merge commit are
   a single build, not one per later stage.
   `gh run list --repo <owner>/<repo> --workflow <file> --commit <sha>` shows one
   build run for that sha.
4. **Promoted, not rebuilt:** the release and deploy stages reference the
   digest from check 2. Their workflow has no build step of its own for it.
5. **The issue is on `factory:release`:**
   `gh issue view <n> --repo <owner>/<repo> --json labels` lists
   `factory:release` and no other `factory:*` label.

## Which enrolled repos meet it today

Checked 2026-12-14. A repo is listed only with a workflow file that was
confirmed to exist.

| Repo | Workflow | Attested and verified | One build per push to main | Promoted, not rebuilt | Meets it |
| --- | --- | --- | --- | --- | --- |
| [adamsuk/software-factory](https://github.com/adamsuk/software-factory) | [`.github/workflows/release.yml`](../../.github/workflows/release.yml) | yes: attests the source archive and fails the release if `gh attestation verify` fails | no: it runs on a `v*` tag or a published release, not on each push to main | not applicable: the source archive is the artifact | **partly** (checks 1, 2 and 5 only) |

Not listed, because no workflow file was confirmed for them:
[adamsuk/viva](https://github.com/adamsuk/viva),
[adamsuk/viva-skills](https://github.com/adamsuk/viva-skills),
[adamsuk/gh-factory](https://github.com/adamsuk/gh-factory) and the delivery
repos in other enrolled organisations. The `gh api` check of their workflow
directories could not be run when this note was written. Until someone runs
`gh api --method GET /repos/<owner>/<repo>/contents/.github/workflows` for
each and adds a row, treat them as not meeting it.

software-factory's file was confirmed in this checkout (`git ls-files`), not
through `gh api`. Re-confirm it with
`gh api --method GET /repos/adamsuk/software-factory/contents/.github/workflows/release.yml --jq .path`.
