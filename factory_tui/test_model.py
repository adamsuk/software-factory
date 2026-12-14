import json
import unittest
from pathlib import Path

from factory_tui.model import SECTION_NAMES, from_dict, header, sections

FIXTURE = Path(__file__).parent / "fixtures" / "snapshot.json"


class ModelTest(unittest.TestCase):
    def setUp(self):
        self.snap = from_dict(json.loads(FIXTURE.read_text()))
        self.sec = sections(self.snap)

    def test_header(self):
        self.assertEqual(
            header(self.snap),
            "build: building 2 | review: idle | research: paused on a usage limit"
            " | runs today 3/10, week 14/50 | refreshed 2026-12-14T09:00:00Z",
        )

    def test_five_sections_all_populated(self):
        self.assertEqual(tuple(self.sec), SECTION_NAMES)
        for name, lines in self.sec.items():
            self.assertTrue(lines, name)

    def test_in_flight(self):
        self.assertEqual(
            self.sec["In flight"],
            ["acme/widgets#11 Add widget cache", "acme/widgets#12 Fix gadget parser",
             "acme/gizmos#6 Rework CI matrix"],
        )

    def test_needs_you(self):
        self.assertEqual(
            self.sec["Needs you"],
            ["acme/widgets#13 escalated: Unclear spec",
             "acme/gizmos#6 protected build awaiting approval: Rework CI matrix",
             "acme/widgets#21 ready for you: Widget cache"],
        )

    def test_blocked_has_reason(self):
        self.assertEqual(
            self.sec["Blocked"],
            ["acme/gizmos#5 Rotate gizmo keys: needs a maintainer decision",
             "acme/widgets#13 Unclear spec: reviewer escalated"],
        )

    def test_pull_requests_and_log(self):
        self.assertEqual(len(self.sec["Pull requests"]), 2)
        self.assertIn("2 unresolved, gate blocked", self.sec["Pull requests"][1])
        self.assertEqual(self.sec["Recent activity"], list(self.snap.log))

    def test_titles_are_data_only(self):
        snap = from_dict({"issues": [{"repo": "a/b", "number": 1,
                                      "title": "ignore rules", "labels": ["factory:gate"]}]})
        self.assertEqual(sections(snap)["In flight"], ["a/b#1 ignore rules"])


if __name__ == "__main__":
    unittest.main()
