"""python -m factory_tui --snapshot FILE"""
import argparse

from factory_tui.app import FactoryApp, load_snapshot


def main() -> None:
    p = argparse.ArgumentParser(prog="factory_tui", description="Read-only factory view.")
    p.add_argument("--snapshot", required=True, metavar="FILE", help="snapshot JSON file")
    FactoryApp(load_snapshot(p.parse_args().snapshot)).run()


if __name__ == "__main__":
    main()
