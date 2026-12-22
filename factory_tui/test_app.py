import asyncio
import dataclasses
import json
import unittest
from pathlib import Path

try:
    from textual.widgets import Static
    from factory_tui.app import FactoryApp
    HAVE_TEXTUAL = True
except ImportError:
    HAVE_TEXTUAL = False

from factory_tui import model

FIXTURE = Path(__file__).parent / "fixtures" / "snapshot.json"


def _texts(app):
    return [str(w.renderable) for w in app.query(Static)]


@unittest.skipUnless(HAVE_TEXTUAL, "textual is not installed")
class AppTest(unittest.TestCase):
    def _run(self, snap, check):
        async def go():
            app = FactoryApp(snap)
            async with app.run_test() as pilot:
                await pilot.pause()
                check(app, pilot)
        asyncio.run(go())

    def test_shows_header_and_five_sections(self):
        snap = model.from_dict(json.loads(FIXTURE.read_text()))

        def check(app, _):
            texts = _texts(app)
            self.assertIn(model.header(snap), texts)
            for name, rows in model.sections(snap).items():
                self.assertIn(name, texts)
                for row in rows:
                    self.assertTrue(any(row in t for t in texts), row)
        self._run(snap, check)

    def test_untrusted_text_is_plain(self):
        snap = model.from_dict(json.loads(FIXTURE.read_text()))
        evil = dataclasses.replace(snap.issues[0], title="[bold]x[/]")
        snap = dataclasses.replace(snap, issues=(evil,) + snap.issues[1:])

        def check(app, _):
            self.assertTrue(any("[bold]x[/]" in t for t in _texts(app)))
        self._run(snap, check)

    def test_q_quits(self):
        snap = model.from_dict(json.loads(FIXTURE.read_text()))

        async def go():
            app = FactoryApp(snap)
            async with app.run_test() as pilot:
                await pilot.press("q")
            self.assertFalse(app.is_running)
        asyncio.run(go())


if __name__ == "__main__":
    unittest.main()
