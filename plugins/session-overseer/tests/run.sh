#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B -c 'import ast, pathlib; ast.parse(pathlib.Path("scripts/overseer.py").read_text(encoding="utf-8"))'
exec python3 -m unittest discover -s tests -p 'test_*.py' -v
