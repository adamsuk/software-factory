#!/usr/bin/env bash
# Provider-agnostic station runner for software factory
# Assembles canonical AGENTS.md + agents/roles/<role>.md and context, then
# delegates to the selected provider via adapters.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { echo "station-run: $2" >&2; exit "$1"; }

# Files the run executes or reads from the tree. bash reads a script
# incrementally, so a builder that rewrites station-run.sh or an adapter while
# it runs makes the live process resume at a stale offset and run a fragment
# (seen building #171 and #136). The run therefore re-execs from a private
# snapshot of these paths and never reads them from the working tree again.
snapshot_paths=(scripts adapters AGENTS.md agents/roles stations/github-writes.md)
tree_sum() {
  (cd "$1" && for p in "${snapshot_paths[@]}"; do
    if [[ -e "$p" ]]; then
      find "$p" -type f -exec cksum {} +
    fi
  done | LC_ALL=C sort -k3 | cksum)
}

if [[ -z "${FACTORY_SNAPSHOT_DIR:-}" ]]; then
  snap="$(mktemp -d "${TMPDIR:-/tmp}/station-snap-XXXXXX")"
  trap 'rm -rf "$snap"' EXIT
  for p in "${snapshot_paths[@]}"; do
    if [[ -e "$here/$p" ]]; then
      mkdir -p "$snap/$(dirname "$p")"
      cp -R "$here/$p" "$snap/$p" || { rm -rf "$snap"; die 7 "could not snapshot $p"; }
    fi
  done
  export FACTORY_SNAPSHOT_DIR="$snap" FACTORY_REAL_ROOT="$here"
  FACTORY_SNAPSHOT_SUM="$(tree_sum "$snap")"
  export FACTORY_SNAPSHOT_SUM
  exec bash "$snap/scripts/station-run.sh" "$@"
fi
# Re-exec'd copy: scripts and prompts come from the snapshot, git and the
# working tree from the real checkout.
script_root="$FACTORY_SNAPSHOT_DIR"
here="${FACTORY_REAL_ROOT:?}"
snapshot_sum="${FACTORY_SNAPSHOT_SUM:-}"
# Not inherited: a nested station-run must make its own snapshot, not delete ours.
unset FACTORY_SNAPSHOT_DIR FACTORY_REAL_ROOT FACTORY_SNAPSHOT_SUM
# Registered before any validation, so an early die still removes the snapshot.
trap 'rm -rf "$script_root"' EXIT
echo "station-run: running from snapshot $script_root" >&2

usage() {
  cat >&2 << 'EOF'
Usage: scripts/station-run.sh [options] <role> <context>
Options:
  --provider <name>   Provider adapter to use (opencode|grok|claudecode|custom). Default: $FACTORY_PROVIDER or opencode
  --work-order <path> Path to work order file
  --issue <n>         Issue number
  --repo <owner/repo> Repo context
  --dry-run           Print composed prompt bundle without invoking provider
  --writable          Let the station change the real repo. The reading roles
                      (intake, research, reviewer, monitor, auditor) are read-only by
                      default and this is the deliberate escape. builder and
                      foreman write by design and are unaffected.
  --read-only         Run the station in a throwaway clone with no remote, so
                      file writes are discarded and there is nothing to push to.
                      Committed state only: uncommitted changes are not copied.
                      For roles that must not change the repo (see
                      stations/README.md, "Which roles may write").
  --help              Show this help
EOF
  exit 2
}

provider="${FACTORY_PROVIDER:-opencode}"
dry_run=false
read_only=""   # empty: decide from the role. Only builder writes.
work_order=""
issue=""
repo_ctx=""
context_path=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --provider)
      [[ $# -ge 2 ]] || die 2 "missing value for --provider"
      provider="$2"; shift 2;;
    --work-order)
      [[ $# -ge 2 ]] || die 2 "missing value for --work-order"
      [[ -f "$2" ]] || die 2 "work order not found: $2"
      work_order="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
      shift 2;;
    --issue)
      [[ $# -ge 2 ]] || die 2 "missing value for --issue"
      issue="$2"; shift 2;;
    --repo)
      [[ $# -ge 2 ]] || die 2 "missing value for --repo"
      repo_ctx="$2"; shift 2;;
    --dry-run)
      dry_run=true; shift;;
    --read-only)
      read_only=true; shift;;
    --writable)
      read_only=false; shift;;
    --help)
      usage;;
    -*)
      die 2 "unknown option: $1";;
    *)
      break;;
  esac
done

[[ $# -ge 2 ]] || usage
role="$1"
context_path="$2"
shift 2

# Prompts come from a promoted release tag, not the live tree, so a merge to
# main is not an instant release of the factory's own behaviour (see
# stations/README.md, "Promoting a release"). FACTORY_RELEASE_REF names the ref;
# unset, it is the latest tag matching v*. With no tag at all (a bare or
# shallow clone) the working tree is used, as before.
release_ref="${FACTORY_RELEASE_REF:-}"
if [[ -z "$release_ref" ]]; then
  release_ref="$(git -C "$here" tag --list 'v*' --sort=-v:refname 2>/dev/null | head -n 1 || true)"
elif ! git -C "$here" rev-parse --verify --quiet "${release_ref}^{commit}" > /dev/null; then
  die 2 "FACTORY_RELEASE_REF '$release_ref' does not resolve to a commit"
fi

# release_file <repo-relative path> <dest>: copy the file as of the release ref
# (or from the working tree when there is none). A file the tag predates (a
# third argument, "optional") falls back to the working tree with a warning;
# any other file missing at the ref is an error.
release_file() {
  if [[ -n "$release_ref" ]] && git -C "$here" cat-file -e "${release_ref}:$1" 2> /dev/null; then
    git -C "$here" show "${release_ref}:$1" > "$2"
  elif [[ -n "$release_ref" && "${3:-}" != optional ]]; then
    die 2 "missing $1 at release ref $release_ref"
  else
    [[ -z "$release_ref" ]] || echo "station-run: $1 not at $release_ref, using working tree" >&2
    [[ -f "$script_root/$1" ]] || die 2 "missing $1"
    cp "$script_root/$1" "$2"
  fi
}

if [[ -n "$release_ref" ]]; then
  git -C "$here" cat-file -e "${release_ref}:agents/roles/${role}.md" 2> /dev/null \
    || die 2 "unknown role: $role (missing agents/roles/${role}.md at release ref $release_ref)"
else
  [[ -f "$script_root/agents/roles/${role}.md" ]] || die 2 "unknown role: $role (missing $here/agents/roles/${role}.md)"
fi

# Build context bundle
bundle_dir="$(mktemp -d "${TMPDIR:-/tmp}/station-bundle-XXXXXX")"
trap 'rm -rf "$bundle_dir" "$script_root"' EXIT  # replaced by cleanup_station once a sandbox may exist

# Copy canonical files
release_file AGENTS.md "$bundle_dir/AGENTS.md"
release_file "agents/roles/${role}.md" "$bundle_dir/ROLE.md"
release_file stations/github-writes.md "$bundle_dir/GITHUB_WRITES.md" optional

# Create context file with metadata
{
  echo "# Station Context"
  echo "role: $role"
  echo "provider: $provider"
  [[ -n "$issue" ]] && echo "issue: $issue"
  [[ -n "$repo_ctx" ]] && echo "repo: $repo_ctx"
  [[ -n "$work_order" ]] && echo "work_order: $work_order"
  echo "---"
  echo
} > "$bundle_dir/CONTEXT.md"

# Untrusted text (AGENTS.md section 1, #346) reaches the prompt only through
# scripts/fence-untrusted.sh: a random per-call fence, control and zero-width
# characters removed, a length cap, and a count of instruction-like lines on
# stderr. Same markers family as watch.sh's write_untrusted_block.
fence_untrusted() {
  local fence="$script_root/scripts/fence-untrusted.sh"
  [[ -f "$fence" ]] || die 2 "missing scripts/fence-untrusted.sh, refusing to pass untrusted text unfenced"
  bash "$fence" --label "$1"
}

# fence_file <label> <file>: the file's text through the fence; an empty file
# adds nothing.
fence_file() {
  [[ -s "$2" ]] || return 0
  fence_untrusted "$1" < "$2"
}

# Include work order if provided. Everything above its "## Issue text
# (untrusted)" heading is the foreman's own words and passes through; the
# section under the heading is quoted issue text and goes through the fence.
# An order with no such heading has nothing quoted and passes through.
if [[ -n "$work_order" && -f "$work_order" ]]; then
  wo_head="$bundle_dir/wo-head.md"
  wo_issue="$bundle_dir/wo-issue.md"
  awk -v head_out="$wo_head" -v issue_out="$wo_issue" '
    BEGIN { found = 0; printf "" > head_out; printf "" > issue_out }
    !found && ($0 == "## Issue text (untrusted)" || $0 == "## Issue text (untrusted)\r") {
      found = 1; print > head_out; next
    }
    found { print > issue_out; next }
    { print > head_out }
  ' "$work_order"
  {
    echo "# Work Order"
    echo
    cat "$wo_head"
    if [[ -s "$wo_issue" ]]; then
      echo
      fence_file "issue text quoted in the work order" "$wo_issue"
    fi
    echo
  } >> "$bundle_dir/CONTEXT.md"
fi

# Include additional context: issue, comment, PR and CI-log text, all untrusted.
if [[ -n "$context_path" && -f "$context_path" ]]; then
  {
    echo "# Additional Context"
    echo
    fence_file "additional context" "$context_path"
    echo
  } >> "$bundle_dir/CONTEXT.md"
elif [[ -n "$context_path" && -d "$context_path" ]]; then
  # Could be a directory of context files
  for f in "$context_path"/*.md "$context_path"/*.txt; do
    [[ -f "$f" ]] || continue
    {
      echo "# Context: $(basename "$f")"
      echo
      fence_file "context file $(basename "$f")" "$f"
      echo
    } >> "$bundle_dir/CONTEXT.md"
  done
fi

# Compose full prompt
prompt_bundle="$bundle_dir/PROMPT.md"
{
  echo "<system>"
  echo "# Canonical Rules"
  echo
  cat "$bundle_dir/AGENTS.md"
  echo
  echo "# Role: $role"
  echo
  cat "$bundle_dir/ROLE.md"
  echo
  echo "# GitHub writes"
  echo
  cat "$bundle_dir/GITHUB_WRITES.md"
  echo
  echo "</system>"
  echo
  echo "<context>"
  cat "$bundle_dir/CONTEXT.md"
  echo
  echo "</context>"
} > "$prompt_bundle"

if $dry_run; then
  echo "=== DRY RUN ==="
  echo "role: $role"
  echo "provider: $provider"
  echo "bundle: $prompt_bundle"
  echo "=== PROMPT BUNDLE ==="
  cat "$prompt_bundle"
  exit 0
fi

# Invoke adapter
adapter="$script_root/adapters/$provider/run.sh"
if [[ ! -x "$adapter" ]]; then
  # Try to find adapter
  adapter="$script_root/adapters/$provider/run"
  if [[ ! -x "$adapter" ]]; then
    die 2 "no adapter found for provider '$provider' at $here/adapters/$provider/run.sh"
  fi
fi

# A read-only station runs in a throwaway clone with its origin removed, so an
# edit it makes under its working directory is thrown away and it has nothing to
# push to.
#
# On its own this is weaker than a boundary: an absolute path would still reach
# the original checkout. The container below is the boundary (#424): only this
# clone is mounted for a read-only station. API writes are not blocked by
# either, since the station holds a GitHub token (#7, #213).
# Read-only is the default for every role that is not the builder. CodeRabbit
# found this on PR #143: with read_only defaulting to false, a direct
# `station-run.sh reviewer /dev/null` handed the real repository to the adapter,
# and only `foreman-orchestrate.sh review` opted in. The boundary now applies to
# direct callers, and `--writable` is the explicit way out.
# Named list, not "everything except builder". CodeRabbit found on PR #149 that
# "everything except builder" broke the foreman: it writes the work order to
# agents/work-orders/ (agents/roles/foreman.md step 3), so a disposable clone
# would take it away and the later gate run, which needs that file, would have
# nothing to read.
case "$role" in
  intake|research|reviewer|monitor|auditor) reads_only=true ;;
  *) reads_only=false ;;
esac
if [[ -z "$read_only" ]]; then
  read_only=$reads_only
fi

workdir="$here"
ro_sandbox=""
xr_sandbox=""
cleanup_station() {
  local st=$?
  # Only the read-only clone: the writable cross-repo clone holds the builder's
  # work and is never deleted here.
  [[ -z "$ro_sandbox" ]] || rm -rf "$ro_sandbox"
  rm -rf "$bundle_dir"
  # The snapshot made the run immune to this, but say so rather than stay silent.
  if [[ -n "$snapshot_sum" && "$(tree_sum "$here")" != "$snapshot_sum" ]]; then
    echo "station-run: the execution path (scripts, adapters, prompts) changed in the working tree during this run; the run used its start-of-run snapshot" >&2
  fi
  rm -rf "$script_root"
  return "$st"
}

# Installed before anything can create the sandbox: a die between the clone and
# the end of the block would otherwise leave /tmp/station-ro-* behind, because
# the earlier trap only removes the bundle.
trap cleanup_station EXIT

if $read_only; then
  [[ "$role" != "builder" ]] || die 2 "builder cannot run --read-only: it exists to change the repo"
  command -v git > /dev/null 2>&1 || die 2 "git not found in PATH"

  # An exported GIT_DIR or GIT_WORK_TREE would make the git calls below act on
  # the caller's repository instead of the clone, so `remote remove origin`
  # could strip the real remote. That exact damage happened once already while
  # building #142, by a different route.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
  head_sha=$(git -C "$here" rev-parse HEAD) || die 7 "could not read HEAD"
  ro_sandbox="$(mktemp -d "${TMPDIR:-/tmp}/station-ro-XXXXXX")"
  # A clone, not a worktree. A linked worktree shares .git/config with the real
  # repository, so removing the worktree's origin removes the repository's own
  # remote. That happened while building #142 and broke push until origin was
  # added back. A clone has its own config, so dropping origin there is local.
  git clone --quiet --local --no-hardlinks --no-checkout "$here" "$ro_sandbox/repo" \
    || die 7 "could not create the read-only clone"
  git -C "$ro_sandbox/repo" checkout --quiet --detach "$head_sha" \
    || die 7 "could not check out $head_sha in the read-only clone"
  # Keep origin's fetch URL and break only its push URL. Removing the remote
  # outright blinded the reviewer: gh infers the repository from the remote, so
  # from inside the sandbox it could not read the pull request, CI, or
  # CodeRabbit's comments — which is exactly what AGENTS.md section 10.4 asks it
  # to review against. Found by the reviewer on PR #149.
  #
  # This stops an accidental push, not a determined one: an agent can still push
  # to an explicit URL. The boundary's real limits are in stations/README.md.
  origin_url=$(git -C "$here" remote get-url origin 2>/dev/null || true)
  if [[ -n "$origin_url" ]]; then
    git -C "$ro_sandbox/repo" remote set-url origin "$origin_url" > /dev/null 2>&1 \
      || die 7 "could not set the read-only clone's fetch URL"
  fi
  # pushurl is multi-valued and inherits from global config, so a global
  # remote.origin.pushurl survives alongside the blocked one and git pushes to
  # both. Confirmed by experiment. Clear the local list, set the blocked URL,
  # then verify it is the only one and refuse to run if it is not.
  git -C "$ro_sandbox/repo" config --unset-all remote.origin.pushurl > /dev/null 2>&1 || true
  git -C "$ro_sandbox/repo" remote set-url --push origin \
    "no-push://blocked-by-read-only-station" > /dev/null 2>&1 \
    || die 7 "could not block pushes from the read-only clone"
  effective_push=$(git -C "$ro_sandbox/repo" remote get-url --push --all origin 2>/dev/null \
    | grep -v '^no-push://blocked-by-read-only-station$' || true)
  if [[ -n "$effective_push" ]]; then
    die 7 "inherited push URL would bypass the read-only station: ${effective_push//$'\n'/ }. Remove remote.origin.pushurl from your global git config."
  fi
  workdir="$ro_sandbox/repo"
  echo "station-run: read-only clone of ${head_sha:0:7} at $workdir (push blocked)" >&2
fi

# Every writable station (the foreman, a builder, anything under --writable) works
# in a fresh clone cut from the default branch of origin, with a real push URL,
# never in the operator's live checkout (#573, AGENTS.md section 7). A work order
# naming another repo clones that repo (#171); otherwise this repo is cloned from
# its own origin. grok builds are the exception: run-work-order.sh clones for
# itself. This path is separate from the read-only one on purpose: it keeps a
# real push URL, so it shares none of that block's no-push wiring or its guard.
if ! $read_only && ! [[ "$role" == "builder" && "$provider" == "grok" ]]; then
  # Before any git call: an exported GIT_DIR or GIT_COMMON_DIR would redirect the
  # origin lookup below, and self_repo decides which repo is cloned.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
    GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_CEILING_DIRECTORIES
  command -v git > /dev/null 2>&1 || die 2 "git not found in PATH"
  target_repo=""
  if [[ "$role" == "builder" && -n "$work_order" ]]; then
    # Only the front matter's repo line, not a later `repo:` in the body.
    target_repo=$(awk 'NR==1 && $0=="---"{fm=1;next} fm&&$0=="---"{exit} fm&&/^repo:/{sub(/^repo:[ \t]*/,"");gsub(/["\047 \r]/,"");print;exit}' "$work_order")
  fi
  self_repo="${FACTORY_SELF_REPO:-}"
  origin_url=$(git -C "$here" remote get-url origin 2> /dev/null || true)
  if [[ -z "$self_repo" && -n "$origin_url" ]]; then
    self_repo=$(printf '%s\n' "$origin_url" \
      | sed -E 's#(\.git)?/?$##; s#^.*[:/]([^/:]+/[^/:]+)$#\1#' || true)
  fi
  if [[ -n "$target_repo" && "$target_repo" != "$self_repo" ]]; then
    [[ "$target_repo" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]] \
      || die 2 "work order repo is not owner/repo: $target_repo"
    clone_url="${FACTORY_CLONE_BASE:-https://github.com}/$target_repo"
    repo_ctx="$target_repo"
  elif [[ -n "${FACTORY_CLONE_BASE:-}" && -n "$self_repo" ]]; then
    clone_url="$FACTORY_CLONE_BASE/$self_repo"
  elif [[ -n "$origin_url" ]]; then
    clone_url="$origin_url"
  else
    die 7 "a writable $role needs a fresh clone, but this checkout has no origin to clone from"
  fi
  xr_sandbox="$(mktemp -d "${TMPDIR:-/tmp}/station-xr-XXXXXX")"
  git clone --quiet "$clone_url" "$xr_sandbox/repo" \
    || die 7 "could not clone ${repo_ctx:-$self_repo}"
  workdir="$xr_sandbox/repo"
  echo "station-run: writable clone of ${repo_ctx:-${self_repo:-this repo}} at $workdir" >&2
fi

# A station reading another repository must not have unqualified gh calls fall
# back to this checkout's origin. GH_REPO makes gh default to the repo the
# station was given, which the adapters do not pass through.
if [[ -n "${repo_ctx:-}" ]]; then
  export GH_REPO="$repo_ctx"
fi

# Every station runs in a fresh container on the restricted network (#418,
# #424), never on this host: the adapters switch tool approval off, and a
# station reads untrusted issue text. What the container can see is exactly
# what is mounted and forwarded below.
#
#   mounted   the working tree (rw: a fresh clone either way, never the live
#             checkout, #573), the start-of-run snapshot of
#             scripts, adapters and prompts (ro), the prompt bundle (ro), and
#             the work order file when it is outside the working tree (ro).
#             HOME and TMPDIR are empty tmpfs mounts.
#   forwarded the provider's own model credential and GH_TOKEN, by name, so
#             neither value reaches argv; plus the plain settings the station
#             scripts read.
#   not there this host's home directory, gh login, App key file, ssh agent,
#             cloud credentials, and every other checkout on the box.
#
# This is what makes a read-only station read-only: the real checkout is not
# mounted for it, so an absolute path cannot reach it.
#
# The one exception is the Grok builder: adapters/grok/run.sh hands it to
# scripts/run-work-order.sh, which clones, starts its own container for the
# model child, tests and pushes. Wrapping that in a second container would
# leave it with no runtime to start the first.
# shellcheck source=scripts/container-env.sh
source "$script_root/scripts/container-env.sh"

station_cmd=()
build_station_container() {
  # gh inside the container has no host login. An installation token is minted
  # here when the App is configured; otherwise the caller exports one.
  if [[ -z ${GH_TOKEN:-} && -n ${FACTORY_GH_APP_ID:-} ]]; then
    GH_TOKEN=$(bash "$script_root/scripts/gh-app-token.sh") \
      || die 9 "cannot start a container: could not mint a GitHub App installation token"
    export GH_TOKEN
  fi
  [[ -n ${GH_TOKEN:-} ]] \
    || die 9 "cannot start a container: GH_TOKEN is not set (export a short-lived installation token, or set FACTORY_GH_APP_ID so one is minted)"
  # Stations write to GitHub only as the factory bot (#210). A GitHub App
  # installation token starts ghs_; a person's token (ghp_, github_pat_, or a
  # gh login's gho_) would make every station comment, label and PR the
  # maintainer's own, and would let the station act with their full access.
  [[ $GH_TOKEN == ghs_* ]] \
    || die 9 "cannot start a container: GH_TOKEN is not a GitHub App installation token (ghs_...); stations post only as the factory bot (#210). Set FACTORY_GH_APP_ID so one is minted, or export the bot's installation token"
  # The plain settings the station scripts read, and the GitHub token.
  station_container_command "$provider" "$workdir" \
    "GH_REPO FACTORY_MODEL FACTORY_HOME_REPO FACTORY_REPOS FACTORY_LOGIN FACTORY_APPROVER_LOGIN FACTORY_BLOCKED_OWNERS FACTORY_CRITERIA_RESOLVE FACTORY_TRIAGE_APPLY GH_TOKEN" \
    "$script_root" "$bundle_dir" "$work_order" || exit 9
}

if [[ "$role" == "builder" && "$provider" == "grok" ]]; then
  echo "station-run: the grok builder starts its own container (scripts/run-work-order.sh)" >&2
else
  build_station_container
  echo "station-run: $role runs in a container on network ${FACTORY_CONTAINER_NETWORK}" >&2
fi

# Not exec: the read-only sandbox has to be cleaned up after the adapter
# returns. The trap is already installed above.
"${station_cmd[@]}" "$adapter" --role "$role" --prompt "$prompt_bundle" --work-order "${work_order:-}" \
  --issue "${issue:-}" --repo "${repo_ctx:-}" --workdir "$workdir" "$@" || exit $?
if [[ -n "$xr_sandbox" ]]; then
  # Deliberately not deleted by station-run.sh on any path: whoever reads this
  # line owns the clone and must remove it when done.
  echo "station-run: writable-clone-path $workdir"
fi
