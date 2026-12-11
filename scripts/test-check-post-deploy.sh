#!/usr/bin/env bash
# Tests for scripts/check-post-deploy.sh against a fake local server (#231).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=$here/check-post-deploy.sh
work=$(mktemp -d)
srv=""
trap '[[ -n $srv ]] && kill "$srv" 2>/dev/null; rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }
[[ -x $script ]] || fail "scripts/check-post-deploy.sh missing"

cat > "$work/server.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        code = 404 if self.path == "/missing" else 200
        self.send_response(code)
        self.send_header("X-Secret-Header", "hunter2-header")
        self.end_headers()
        self.wfile.write(b"service healthy hunter2-body")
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

run() { out=$("$script" "$@" 2>&1) && rc=0 || rc=$?; }
leak() { [[ $out != *hunter2* ]] || fail "$1: output leaked header or body"; }

run "$base/ok" 200;                      [[ $rc == 0 ]] || fail "match: rc=$rc"; leak match; pass "status match exits 0"
run "$base/ok" 200 "service healthy";    [[ $rc == 0 ]] || fail "body match: rc=$rc"; pass "body match exits 0"
run "$base/missing" 200;                 [[ $rc == 1 ]] || fail "status mismatch: rc=$rc"; leak mismatch; pass "status mismatch exits 1"
run "$base/missing" 404;                 [[ $rc == 0 ]] || fail "expected 404: rc=$rc"; pass "expected 404 exits 0"
run "$base/ok" 200 "no such text";       [[ $rc == 1 ]] || fail "body mismatch: rc=$rc"; leak body; pass "body mismatch exits 1"
kill "$srv"; wait "$srv" 2>/dev/null || true; srv=""
run "$base/ok" 200;                      [[ $rc == 1 ]] || fail "unreachable: rc=$rc"; pass "unreachable server exits 1"
run;                                     [[ $rc == 2 ]] || fail "usage: rc=$rc"; pass "no arguments exits 2"
run "ftp://x" 200;                       [[ $rc == 2 ]] || fail "bad url: rc=$rc"; pass "non-http url exits 2"
