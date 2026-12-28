#!/usr/bin/env python3
"""Check that plugin manifests and their marketplace entries agree.

A marketplace entry repeats the version and description from
plugins/<name>/.claude-plugin/plugin.json. This script fails when the two
drift, when a plugin is listed on only one side, or when an entry's source
does not point at the named plugin directory.

Usage: python3 scripts/check-marketplace-sync.py [REPO_ROOT]
Exit codes: 0 in sync, 1 drift, 2 unreadable or invalid manifest.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path


def load(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        print("cannot read %s: %s" % (path, exc), file=sys.stderr)
        raise SystemExit(2)


def load_object(path: Path, what: str) -> dict:
    data = load(path)
    if not isinstance(data, dict):
        print("%s must be a JSON object: %s" % (what, path), file=sys.stderr)
        raise SystemExit(2)
    return data


def main(argv: list[str]) -> int:
    root = Path(argv[0]) if argv else Path(__file__).resolve().parent.parent
    marketplace = load_object(root / ".claude-plugin" / "marketplace.json",
                              "marketplace manifest")
    entries = marketplace.get("plugins", [])
    if not isinstance(entries, list):
        print("marketplace manifest plugins must be a list: %s"
              % (root / ".claude-plugin" / "marketplace.json"), file=sys.stderr)
        raise SystemExit(2)
    problems = []
    listed = {}

    for entry in entries:
        if not isinstance(entry, dict):
            print("marketplace entry must be a JSON object: %r" % (entry,), file=sys.stderr)
            raise SystemExit(2)
        name = entry.get("name")
        source = entry.get("source")
        if not isinstance(name, str) or not isinstance(source, str):
            problems.append("marketplace entry without a string name/source: %r" % (entry,))
            continue
        if name in listed:
            problems.append("%s: duplicate marketplace entry" % name)
        else:
            listed[name] = entry
        plugin_dir = root / source
        manifest = load_object(plugin_dir / ".claude-plugin" / "plugin.json",
                               "plugin manifest")
        if manifest.get("name") != name:
            problems.append("%s: plugin.json names %r" % (name, manifest.get("name")))
        if plugin_dir.name != name:
            problems.append("%s: source %r points at another directory" % (name, source))
        for key in ("version", "description"):
            if manifest.get(key) != entry.get(key):
                problems.append("%s: %s differs\n  plugin.json: %r\n  marketplace: %r"
                                % (name, key, manifest.get(key), entry.get(key)))

    for manifest_path in sorted(root.glob("plugins/*/.claude-plugin/plugin.json")):
        name = manifest_path.parent.parent.name
        if name not in listed:
            problems.append("%s: not listed in .claude-plugin/marketplace.json" % name)

    if problems:
        print("\n".join(problems), file=sys.stderr)
        return 1
    print("OK: %d plugins in sync with the marketplace" % len(listed))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
