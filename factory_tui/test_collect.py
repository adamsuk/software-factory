import json
import os
import stat
import tempfile
import unittest
from datetime import datetime, timezone
from pathlib import Path

from factory_tui import collect

FIX = Path(__file__).parent / "fixtures" / "state"
NOW = datetime(2026, 12, 14, 12, tzinfo=timezone.utc)
GQL = {"data": {"repository": {
    "issues": {"nodes": [
        {"number": 5, "title": "Broken", "labels": {"nodes": [{"name": "factory:blocked"}]}},
        {"number": 6, "title": "Go", "labels": {"nodes": [{"name": "factory:building"}]}}]},
    "pullRequests": {"nodes": [{"number": 9, "title": "Fix", "headRefName": "factory/6-x"}]}}}}


class CollectTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir=Path(__file__).parent)  # not /tmp: may be noexec
        self.addCleanup(self.tmp.cleanup)
        self.bin = Path(self.tmp.name)
        self.calls = self.bin / "calls"
        gh = self.bin / "gh"
        gh.write_text(f"#!/bin/sh\necho \"$@\" >> {self.calls}\ncat {self.bin}/out.json\n")
        gh.chmod(gh.stat().st_mode | stat.S_IEXEC)
        (self.bin / "out.json").write_text(json.dumps(GQL))
        old = os.environ.get("PATH", "")
        os.environ["PATH"] = f"{self.bin}:{old}"
        self.addCleanup(os.environ.__setitem__, "PATH", old)

    def test_fixture_state(self):
        s = collect.snapshot(FIX, "acme/w", NOW)
        self.assertEqual([(x.name, x.state, x.building) for x in s.lanes], [("main", "building", 1)])
        self.assertEqual((s.budget.runs_today, s.budget.runs_week, s.budget.limit_today), (1, 2, 10))
        self.assertEqual(s.log, ("09:00 cycle", "09:01 build"))
        self.assertEqual({i.number: i.blocked_reason for i in s.issues}[5], "run-work-order.sh exited 2")

    def test_one_graphql_call_per_repo(self):
        collect.snapshot(FIX, "acme/w acme/x", NOW)
        calls = self.calls.read_text().splitlines()
        self.assertEqual(len([c for c in calls if c.startswith("api graphql")]), 2)

    def test_missing_state_is_empty(self):
        (self.bin / "out.json").write_text("not json")
        s = collect.snapshot(self.bin / "nope", "acme/w", NOW)
        self.assertEqual((s.lanes, s.issues, s.prs, s.log), ((), (), (), ()))
        self.assertEqual(s.budget.runs_today, 0)


if __name__ == "__main__":
    unittest.main()
