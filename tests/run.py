#!/usr/bin/env python3
"""Run focused plugin tests using temporary map fixtures."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / "tools"))
from fixtures import create

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--luajit", default=os.environ.get("LUAJIT", "luajit"))
parser.add_argument("--koreader-base", type=Path, default=os.environ.get("KOREADER_BASE"))
args = parser.parse_args()
if not args.koreader_base:
    parser.error("pass --koreader-base or set KOREADER_BASE to the KOReader base source directory")

with tempfile.TemporaryDirectory(prefix="offlinemap-tests-") as temp:
    out = Path(temp)
    create(out)
    sources = [root / "main.lua", root / "_meta.lua", *sorted((root / "offlinemap").rglob("*.lua"))]
    subprocess.run([args.luajit, "tests/run.lua", str(out),
                    str(args.koreader_base.resolve()), *map(str, sources)], cwd=root, check=True)
