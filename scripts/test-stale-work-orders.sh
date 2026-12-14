#!/usr/bin/env bash
# Behaviour tests for scripts/stale-work-orders.sh. ShellCheck covers this file.
# Runs against a temp tree; fake gh/curl on PATH record any use (must be none).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/stale-work-orders.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tree=$work/tree
bin=$work/bin
mkdir -p "$tree/agents/work-orders" "$tree/docs" "$bin" "$work/out"
for f in a b c d; do echo "work order $f" > "$tree/agents/work-orders/wo-$f.md"; done
echo "see wo-c.md for history" > "$tree/docs/fixture.txt"
echo "wo-b.md is only mentioned in a work order" > "$tree/agents/work-orders/wo-a.md"
for t in gh curl wget; do
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s/netcalls"\n' "$t" "$work" > "$bin/$t"
  chmod +x "$bin/$t"
done

rec() { # path state merged(yes|no) [extra json fields]
  local prs='[]'
  [[ $3 == yes ]] && prs='[{"number":1,"merged_at":"2026-12-01T00:00:00Z"}]'
  [[ $3 == no ]] && prs='[{"number":2,"merged_at":null}]'
  printf '{"path":"agents/work-orders/%s","issue_repo":"o/r","issue":1,"issue_state":"%s","target_repo":"o/t","related_prs":%s%s}' \
    "$1" "$2" "$prs" "${4:-}"
}

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
pass() { echo "ok: $tname"; }
run() { STALE_WO_ROOT=$tree PATH="$bin:$PATH" bash "$script" "$1" 2>&1; }
section() { # section name of output: lines between header $1 and next header
  awk -v h="$1" '/^[A-Za-z]/{on=index($0,h)==1; next} on' <<< "$out"
}

tname="fixture cases a-d"
printf '[%s,%s,%s,%s]' "$(rec wo-a.md closed yes)" "$(rec wo-b.md closed no)" \
  "$(rec wo-c.md closed yes)" "$(rec wo-d.md open yes)" > "$work/o.json"
before=$(cd "$tree" && find . -type f -exec cksum {} + | sort)
out=$(run "$work/o.json") || fail "nonzero exit: $out"
cand=$(section "Candidates"); keep=$(section "Keep")
grep -q 'wo-a.md' <<< "$cand" || fail "a not candidate: $out"
grep -q 'wo-d.md' <<< "$cand" || fail "d not candidate: $out"
grep -q 'wo-b.md' <<< "$keep" || fail "b not keep: $out"
grep -q 'wo-c.md' <<< "$keep" || fail "c not keep: $out"
! grep -q 'wo-b.md\|wo-c.md' <<< "$cand" || fail "keep leaked into candidates"
pass

tname="no writes, no network, no credentials"
after=$(cd "$tree" && find . -type f -exec cksum {} + | sort)
[[ $before == "$after" ]] || fail "tree changed"
[[ ! -e $work/netcalls ]] || fail "network tool used: $(cat "$work/netcalls")"
! grep -Eq 'gh |curl|wget|GH_TOKEN|hosts\.yml' "$script" || fail "script mentions network/credentials"
pass

tname="merge_allowed field has no effect"
for v in true false; do
  printf '[%s,%s]' "$(rec wo-d.md open yes ",\"merge_allowed\":$v")" \
    "$(rec wo-b.md open no ",\"merge_allowed\":$v")" > "$work/m-$v.json"
  run "$work/m-$v.json" > "$work/out/$v" || fail "exit"
done
cmp -s "$work/out/true" "$work/out/false" || fail "output differs by merge_allowed"
grep -q 'retire candidate' "$work/out/true" || fail "d not retire"
pass

tname="issue_state is not a gate"
printf '[%s]' "$(rec wo-d.md open yes)" > "$work/s1.json"
printf '[%s]' "$(rec wo-d.md closed yes)" > "$work/s2.json"
out=$(run "$work/s1.json"); section Candidates | grep -q wo-d.md || fail "open not candidate"
out=$(run "$work/s2.json"); section Candidates | grep -q wo-d.md || fail "closed not candidate"
pass

tname="incomplete, missing and odd records are keep"
cat > "$work/i.json" << 'J'
[{"path":"agents/work-orders/wo-d.md","related_prs":[{"number":1,"merged_at":"2026-12-01"}]},
 {"path":"agents/work-orders/nope.md","issue_repo":"o/r","issue":1,"target_repo":"o/t","related_prs":[{"number":1,"merged_at":"2026-12-01"}]},
 {"path":"../x.md","issue_repo":"o/r","issue":1,"target_repo":"o/t","related_prs":[{"number":1,"merged_at":"2026-12-01"}]},
 "junk", {}]
J
out=$(run "$work/i.json") || fail "exit: $out"
[[ -z $(section Candidates) ]] || fail "something retired: $out"
[[ $(section Keep | wc -l) -eq 5 ]] || fail "expected 5 keeps: $out"
pass

tname="object wrapper and bad usage"
printf '{"records":[%s]}' "$(rec wo-d.md open yes)" > "$work/w.json"
out=$(run "$work/w.json"); section Candidates | grep -q wo-d.md || fail "wrapper not read"
if bash "$script" >/dev/null 2>&1; then fail "no-arg should fail"; fi
pass
