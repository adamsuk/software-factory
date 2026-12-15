import asyncio
import dataclasses
import unittest
import importlib.util
import subprocess
import sys
from pathlib import Path

REQUIREMENTS = Path(__file__).resolve().parent.parent / "requirements.txt"


def ensure_textual() -> None:
    """Install the pinned dependencies when textual is missing (CI runs no pip step)."""
    if importlib.util.find_spec("textual") is None:
        cmd = [sys.executable, "-m", "pip", "install", "--quiet", "-r", str(REQUIREMENTS)]
        if subprocess.run(cmd).returncode != 0:
            # PEP 668 system Python: retry into the user site.
            subprocess.run(cmd + ["--user", "--break-system-packages"], check=True)


ensure_textual()

from factory_tui.app import FactoryApp, load_snapshot
from factory_tui.model import SECTION_NAMES, header, sections

FIXTURE = Path(__file__).parent / "fixtures" / "snapshot.json"


def texts(app) -> list:
    return [str(w.render()) for w in app.query("Static")]


class AppTest(unittest.TestCase):
    def run_app(self, snap, check):
        async def go():
            app = FactoryApp(snap)
            async with app.run_test() as pilot:
                await pilot.pause()
                check(app, pilot)
                return app
        return asyncio.run(go())

    def test_shows_header_and_five_sections(self):
        snap = load_snapshot(str(FIXTURE))

        def check(app, _pilot):
            shown = texts(app)
            self.assertIn(header(snap), shown)
            for name, rows in sections(snap).items():
                self.assertIn(name, shown)
                self.assertIn("\n".join(rows) or "(none)", shown)
            self.assertEqual(len(app.query(".title")), len(SECTION_NAMES))

        self.run_app(snap, check)

    def test_markup_in_titles_renders_literally(self):
        snap = load_snapshot(str(FIXTURE))
        evil = "[bold]x[/] [link=http://e]y[/link]"
        snap = dataclasses.replace(
            snap,
            issues=tuple(dataclasses.replace(i, title=evil) for i in snap.issues),
            prs=tuple(dataclasses.replace(p, title=evil) for p in snap.prs),
        )
        self.run_app(snap, lambda app, _p: self.assertTrue(any(evil in t for t in texts(app))))

    def test_q_quits(self):
        async def go():
            app = FactoryApp(load_snapshot(str(FIXTURE)))
            async with app.run_test() as pilot:
                await pilot.press("q")
                await pilot.pause()
            return app

        self.assertFalse(asyncio.run(go()).is_running)


if __name__ == "__main__":
    unittest.main()
