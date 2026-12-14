"""Read-only factory TUI collector: builds a model Snapshot from real sources.
A missing or unreadable source gives an empty section; titles are untrusted data."""
from __future__ import annotations

import json
import os
import re
import subprocess
from datetime import datetime, timedelta, timezone
from pathlib import Path

from factory_tui.model import PR, Budget, Issue, Lane, Snapshot

QUERY = """query($o:String!,$n:String!){repository(owner:$o,name:$n){
issues(states:OPEN,first:100,labels:[%s]){nodes{number title labels(first:20){nodes{name}}}}
pullRequests(states:OPEN,first:50){nodes{number title headRefName}}}}"""
LABELS = ",".join(f'"factory:{x}"' for x in ("building", "gate", "review", "merge", "blocked"))
STATUS_RE = re.compile(r"^(\S+)#(\d+) .*\bchecks=(\S+) .*\bverdict=(\S+)")
THREADS_RE = re.compile(r"\bthreads=(\d+)")


def _read(path: Path) -> str:
    try:
        return path.read_text(errors="replace")
    except OSError:
        return ""


def _tail(path: Path, n: int) -> list:
    return [x for x in _read(path).splitlines() if x.strip()][-n:]


def _run(cmd: list, timeout: int = 60) -> str:
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except (OSError, subprocess.SubprocessError):
        return ""
    return r.stdout if r.returncode == 0 else ""


def _parse(raw: str) -> dict:
    try:
        data = json.loads(raw or "null")
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def _lanes(watch: Path) -> tuple:
    """Lane state from `status` / `status-build` ("building N" or "paused"); idle otherwise."""
    out = []
    for name, f in (("main", "status"), ("build", "status-build")):
        words = _read(watch / f).split()
        if words:
            n = int(words[1]) if len(words) > 1 and words[1].isdigit() else 0
            out.append(Lane(name, words[0] if words[0] in ("building", "paused") else "idle", n))
    return tuple(out)


def _budget(home: Path, now: datetime) -> Budget:
    b = _parse(_read(home / "factory-budget.json"))
    today, week = now.strftime("%Y-%m-%d"), (now - timedelta(days=6)).strftime("%Y-%m-%d")
    dates = [ln.split(",")[0].strip('" ')[:10] for ln in _read(home / "factory-ledger.csv").splitlines()[1:]]

    def cap(*keys):
        for k in keys:
            if isinstance(b.get(k), int):
                return b[k]
        return 0
    return Budget(sum(d == today for d in dates), sum(week <= d <= today for d in dates),
                  cap("max_build_runs_per_day", "max_grok_build_runs_per_day"),
                  cap("max_build_runs_per_week", "max_grok_build_runs_per_week"))


def _fail_reasons(watch: Path) -> dict:
    """Map 'owner/repo#N' keys loosely: build-fail-<slug>-<N> -> reason text."""
    pat = r"^## \S+ build-fail-.+-(\d+)\n\n(.*)$"
    return {int(n): r for n, r in re.findall(pat, _read(watch / "needs-scott.md"), re.M)}


def _issues(repo: str, gh: dict, reasons: dict) -> tuple:
    nodes = (((gh.get("data") or {}).get("repository") or {}).get("issues") or {}).get("nodes") or []
    out = []
    for n in nodes:
        labels = tuple(x["name"] for x in (n.get("labels") or {}).get("nodes") or [])
        out.append(Issue(repo, n["number"], n.get("title", ""), labels,
                         reasons.get(n["number"], "") if "factory:blocked" in labels else ""))
    return tuple(out)


def _prs(repo: str, gh: dict, status_script: Path) -> tuple:
    nodes = (((gh.get("data") or {}).get("repository") or {}).get("pullRequests") or {}).get("nodes") or []
    titles = {n["number"]: n.get("title", "") for n in nodes
              if str(n.get("headRefName", "")).startswith("factory/")}
    if not titles:
        return ()
    out = []
    for line in _run(["bash", str(status_script), repo]).splitlines():
        m = STATUS_RE.match(line)
        if not m or m.group(1) != repo or int(m.group(2)) not in titles:
            continue
        t = THREADS_RE.search(line)
        checks = "green" if m.group(3) == "green" else "pending" if m.group(3) in ("pending", "none") else "red"
        out.append(PR(repo, int(m.group(2)), titles[int(m.group(2))], checks, "",
                      int(t.group(1)) if t else 0, m.group(4), "tier=high" in line.split()))
    return tuple(out)


def snapshot(home=None, repos=None, now=None) -> Snapshot:
    home = Path(home or os.environ.get("FACTORY_HOME") or Path.home() / ".local/share/software-factory")
    repos = (os.environ.get("FACTORY_REPOS", "") if repos is None else repos)
    repos = repos.split() if isinstance(repos, str) else list(repos)
    now = now or datetime.now(timezone.utc)
    watch = Path(os.environ.get("FACTORY_WATCH_ROOT") or home / "factory-watch")
    status_script = Path(__file__).resolve().parent.parent / "scripts" / "pr-status.sh"
    reasons = _fail_reasons(watch)
    issues, prs = [], []
    for repo in repos:
        owner, _, name = repo.partition("/")
        raw = _run(["gh", "api", "graphql", "-f", f"query={QUERY % LABELS}", "-f", f"o={owner}", "-f", f"n={name}"])
        gh = _parse(raw)
        issues += _issues(repo, gh, reasons)
        prs += _prs(repo, gh, status_script)
    log = tuple(_tail(watch / "watch.log", 10) + _tail(watch / "watch-build.log", 10))
    return Snapshot(now.strftime("%Y-%m-%dT%H:%M:%SZ"), _lanes(watch), tuple(issues), tuple(prs),
                    _budget(home, now), log)
