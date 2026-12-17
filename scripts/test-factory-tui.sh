#!/usr/bin/env bash
# Runs the factory TUI tests (model, collect; standard-library unittest). Never skips.
set -euo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
command -v python3 >/dev/null 2>&1 || {
  echo "python3 is required; install it (for example: sudo apt install python3)" >&2
  exit 1
}
cd "$root"
python3 -m unittest discover -s factory_tui -t . -p 'test_*.py' -v
