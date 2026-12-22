"""Read-only full-screen factory view: the header and the five sections."""
from __future__ import annotations

from rich.text import Text
from textual.app import App, ComposeResult
from textual.containers import VerticalScroll
from textual.widgets import Static

from factory_tui import model


class FactoryApp(App):
    BINDINGS = [("q", "quit", "Quit")]

    def __init__(self, snapshot: model.Snapshot) -> None:
        super().__init__()
        self.snapshot = snapshot

    def compose(self) -> ComposeResult:
        # Text objects never parse markup: titles and reasons are untrusted data.
        yield Static(Text(model.header(self.snapshot)), id="header")
        with VerticalScroll():
            for name, rows in model.sections(self.snapshot).items():
                yield Static(Text(name, style="bold"), classes="section-title")
                body = "\n".join(rows) if rows else "(none)"
                yield Static(Text(body), classes="section-body")
