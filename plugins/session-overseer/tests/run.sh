#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
python3 -m py_compile scripts/overseer.py
exec python3 -m unittest discover -s tests -p 'test_*.py' -v
