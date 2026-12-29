#!/usr/bin/env python3
"""Run the scripts/test_plugin_deploy_*.py suites."""
from __future__ import annotations

import importlib
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

MODULES = ("test_plugin_deploy_core", "test_plugin_deploy_overseer")


def load_suite():
    loader = unittest.TestLoader()
    suite = unittest.TestSuite()
    for name in MODULES:
        suite.addTests(loader.loadTestsFromModule(importlib.import_module(name)))
    return suite


if __name__ == "__main__":
    result = unittest.TextTestRunner(verbosity=1).run(load_suite())
    sys.exit(0 if result.wasSuccessful() else 1)
