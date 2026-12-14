"""Read-only full-screen factory view. Titles and reasons are untrusted: never parsed as markup."""
from __future__ import annotations

import json

from textual.app import App, ComposeResult
from textual.containers import VerticalScroll
from textual.widgets import Static

from factory_tui.model import from_dict, header, sections


class FactoryApp(App):
    BINDINGS = [("q", "quit", "Quit")]
    CSS = "#header {background: $boost; padding: 0 1;} .title {text-style: bold; padding: 1 1 0 1;}"

    def __init__(self, snapshot) -> None:
        super().__init__()
        self.snapshot = snapshot

    def compose(self) -> ComposeResult:
        # markup=False: issue and PR text must render literally, never as Rich/Textual markup.
        yield Static(header(self.snapshot), id="header", markup=False)
        with VerticalScroll():
            for name, rows in sections(self.snapshot).items():
                yield Static(name, classes="title", markup=False)
                yield Static("\n".join(rows) or "(none)", classes="rows", markup=False)


def load_snapshot(path: str):
    with open(path, encoding="utf-8") as f:
        return from_dict(json.load(f))
