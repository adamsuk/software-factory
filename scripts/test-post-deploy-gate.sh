#!/usr/bin/env bash
# mark_linked_done withholds factory:done while a named post-deploy check has
# not passed, and still applies it when none is named (#231). Offline: extracts
# the functions from watch.sh, stubs gh-facing helpers, uses a fake server.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$here/watcher/watch.sh
work=$(mktemp -d)
srv=""
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

for fn in post_deploy_ok mark_linked_done; do
  awk -v f="$fn" '$0 ~ "^"f"\\(\\)" {p=1} p {print} p && /^\}/ {exit}' "$src" >> "$work/fn.sh"
done
grep -q '^post_deploy_ok()' "$work/fn.sh" || fail "post_deploy_ok not found in watch.sh"
# shellcheck disable=SC1091
source "$work/fn.sh"

cat > "$work/server.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200 if self.path == "/ok" else 500)
        self.end_headers()
        self.wfile.write(b"up")
    def log_message(self, *a):
        pass
s = http.server.HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(s.server_address[1]))
s.serve_forever()
PY
python3 -I "$work/server.py" "$work/port" &
srv=$!
for _ in $(seq 50); do [[ -s $work/port ]] && break; sleep 0.1; done
[[ -s $work/port ]] || fail "fake server did not start"
export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
base=http://127.0.0.1:$(cat "$work/port")

# shellcheck disable=SC2034
HOME_REPO=o/home
post_deploy_script() { printf "%s\n" "$here/check-post-deploy.sh"; }
log() { :; }
note() { :; }
parse_close_targets() { echo "o/r 7"; }
# shellcheck disable=SC2329
work_order_text() { cat "$work/wo.md"; }
swap_factory_label() { echo "$1#$2 $3" >> "$work/labels"; }

run() { : > "$work/labels"; mark_linked_done o/r "Closes #7" || true; }
want_done() { [[ -s $work/labels ]] || fail "$1: factory:done not applied"; pass "$1"; }
want_held() { [[ ! -s $work/labels ]] || fail "$1: factory:done applied"; pass "$1"; }

printf -- '---\nissue: 7\n---\n## Goal\nx\n' > "$work/wo.md"
run; want_done "no named check reaches factory:done"
printf -- '---\nissue: 7\npost_deploy_url: %s/ok\npost_deploy_status: 200\n---\n' "$base" > "$work/wo.md"
run; want_done "passing check reaches factory:done"
printf -- '---\nissue: 7\npost_deploy_url: "%s/bad"\npost_deploy_status: 200\n---\n' "$base" > "$work/wo.md"
run; want_held "failing check withholds factory:done"
printf -- '---\nissue: 7\npost_deploy_url: %s/ok\npost_deploy_status: 200\npost_deploy_contains: "nope"\n---\n' "$base" > "$work/wo.md"
run; want_held "body mismatch withholds factory:done"
printf -- '---\nissue: 7\n---\npost_deploy_url: %s/bad\n' "$base" > "$work/wo.md"
run; want_done "field outside front matter is ignored"
kill "$srv"; wait "$srv" 2>/dev/null || true; srv=""
printf -- '---\nissue: 7\npost_deploy_url: %s/ok\n---\n' "$base" > "$work/wo.md"
run; want_held "unreachable server withholds factory:done"

# Fetch failure (gh error, rate limit, missing file) must fail closed.
# shellcheck disable=SC2329
work_order_text() { return 1; }
run; want_held "work order fetch failure withholds factory:done"
work_order_text() { :; }
run; want_held "empty work order withholds factory:done"
