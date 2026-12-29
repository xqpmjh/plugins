#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -B -c 'import ast, pathlib; [ast.parse(p.read_text(encoding="utf-8")) for p in sorted(pathlib.Path("scripts").rglob("*.py"))]'
exec python3 -B -m unittest discover -s tests -p 'test_*.py' -v
