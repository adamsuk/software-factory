#!/usr/bin/env bash
# Static guard for containers/watcher/Containerfile (#601): the image must be
# able to create a venv (python3-venv, since run-work-order.sh setup_python
# runs `python3 -m venv`) and must install the same pinned, digest-checked
# ShellCheck as .github/workflows/lint.yml. Offline; reads files only.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
cf=$root/containers/watcher/Containerfile
lint=$root/.github/workflows/lint.yml
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

[[ -f $cf ]] || fail "missing $cf"
[[ -f $lint ]] || fail "missing $lint"

# The apt install block: from "apt-get install" to the line that ends it.
apt=$(awk '/apt-get install -y/ {p=1} p {print} p && !/\\$/ {exit}' "$cf")
[[ -n $apt ]] || fail "no 'apt-get install -y' block in the Containerfile"
grep -Eq '(^|[[:space:]])python3-venv([[:space:]]|$)' <<< "$apt" \
  || fail "python3-venv is not in the Containerfile apt install line"
pass "python3-venv is installed"

lint_ver=$(sed -n 's/^ *SHELLCHECK_VERSION: *"\{0,1\}\([0-9.]*\)"\{0,1\} *$/\1/p' "$lint" | head -1)
lint_sha=$(sed -n 's/^ *SHELLCHECK_SHA256: *\([0-9a-f]\{64\}\) *$/\1/p' "$lint" | head -1)
[[ -n $lint_ver ]] || fail "SHELLCHECK_VERSION not found in lint.yml"
[[ -n $lint_sha ]] || fail "SHELLCHECK_SHA256 not found in lint.yml"

cf_ver=$(sed -n 's/^ARG SHELLCHECK_VERSION=\(.*\)$/\1/p' "$cf" | head -1)
cf_sha=$(sed -n 's/^ARG SHELLCHECK_SHA256=\(.*\)$/\1/p' "$cf" | head -1)
[[ $cf_ver == "$lint_ver" ]] || fail "ShellCheck version: Containerfile '$cf_ver', lint.yml '$lint_ver'"
[[ $cf_sha == "$lint_sha" ]] || fail "ShellCheck SHA256: Containerfile '$cf_sha', lint.yml '$lint_sha'"
grep -q 'sha256sum -c' <<< "$(grep -A3 'shellcheck.tar.gz' "$cf")" \
  || fail "the ShellCheck download is not checked with sha256sum -c"
pass "ShellCheck $lint_ver pinned and digest-checked, matches lint.yml"
