#!/usr/bin/env bash
# Usage: stale-work-orders.sh <outcomes.json>
# Read-only, offline report: sorts work orders into "candidate to retire" and
# "keep", one line of reason each. Reads only the given JSON file and the
# working tree; makes no network calls, reads no credentials, writes nothing.
#
# Retire candidate: a related PR has a non-null merged_at AND the work order's
# exact filename appears nowhere in the tree outside agents/work-orders/.
# Everything else, including any record that cannot be fully evaluated, is keep.
# issue_state is informational only; merge_allowed-style fields are ignored.
# STALE_WO_ROOT overrides the tree to search (default: the repo root).
set -euo pipefail

if [[ $# -ne 1 || ! -f $1 ]]; then
  echo "usage: stale-work-orders.sh <outcomes.json>" >&2
  exit 2
fi
outcomes=$1
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=${STALE_WO_ROOT:-$(cd "$here/.." && pwd)}
outcomes_abs=$(cd "$(dirname "$outcomes")" && pwd)/$(basename "$outcomes")

records=$(jq -c '
  (if type == "array" then .
   else (.records // ([.[]? | select(type == "array")][0]) // []) end)
  | .[]' "$outcomes") || { echo "stale-work-orders: cannot parse $outcomes" >&2; exit 2; }

candidates=()
keeps=()

referenced_elsewhere() {
  local name=$1 f
  while IFS= read -r f; do
    [[ $f == "$outcomes_abs" ]] && continue
    case ${f#"$root"/} in agents/work-orders/*) continue ;; esac
    return 0
  done < <(grep -rlF --exclude-dir=.git -e "$name" "$root" 2>/dev/null || true)
  return 1
}

while IFS= read -r rec; do
  [[ -n $rec ]] || continue
  info=$(jq -r '
    if type != "object" then "bad\t"
    else
      (.path) as $p
      | if ($p | type) != "string" or $p == "" or
           (.issue_repo | type) != "string" or .issue_repo == "" or
           (.target_repo | type) != "string" or .target_repo == "" or
           (.issue == null) or ((.issue | type) != "number" and (.issue | type) != "string") or
           (.related_prs | type) != "array"
        then "incomplete\t" + (if ($p | type) == "string" then $p else "" end)
        else "ok\t" + $p + "\t" +
          (if any(.related_prs[]; type == "object" and .merged_at != null and .merged_at != "")
           then "merged" else "unmerged" end)
        end
    end' <<< "$rec")
  IFS=$'\t' read -r status path merged <<< "$info"
  label=${path:-"(unknown record)"}
  case $status in
    bad) keeps+=("(non-object record): keep, record is not an object") ;;
    incomplete) keeps+=("$label: keep, record missing or incomplete") ;;
    *)
      name=$(basename -- "$path")
      if [[ $path == *..* || $path != agents/work-orders/* || ! -f "$root/$path" ]]; then
        keeps+=("$path: keep, not an existing file under agents/work-orders/")
      elif [[ $merged != merged ]]; then
        keeps+=("$path: keep, no merged related PR")
      elif referenced_elsewhere "$name"; then
        keeps+=("$path: keep, filename referenced outside agents/work-orders/")
      else
        candidates+=("$path: retire candidate, merged PR and filename referenced nowhere else")
      fi
      ;;
  esac
done <<< "$records"

echo "Candidates to retire (${#candidates[@]}):"
for l in "${candidates[@]+"${candidates[@]}"}"; do echo "  $l"; done
echo "Keep (${#keeps[@]}):"
for l in "${keeps[@]+"${keeps[@]}"}"; do echo "  $l"; done
