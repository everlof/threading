#!/usr/bin/env python3
"""Repository entry point for the same installer helper bundled with Threading."""
from pathlib import Path
import runpy

runpy.run_path(str(Path(__file__).resolve().parents[1] / "Sources/Threading/Resources/ios_app_install.py"), run_name="__main__")
