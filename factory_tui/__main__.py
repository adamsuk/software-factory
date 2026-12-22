"""python -m factory_tui --snapshot FILE"""
from __future__ import annotations

import argparse
import json

from factory_tui import model


def main(argv=None) -> None:
    parser = argparse.ArgumentParser(prog="factory_tui")
    parser.add_argument("--snapshot", required=True, help="snapshot JSON file")
    args = parser.parse_args(argv)
    with open(args.snapshot, encoding="utf-8") as f:
        snap = model.from_dict(json.load(f))
    from factory_tui.app import FactoryApp

    FactoryApp(snap).run()


if __name__ == "__main__":
    main()
