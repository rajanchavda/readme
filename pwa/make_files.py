#!/usr/bin/env python3
"""Writes pwa/files.js: every file the web app needs offline, and a version made from their contents, which
it also puts in sw.js.

Run it after changing anything in pwa/ or Readme/Web/. With --check it only says whether it's up to date.
"""
import hashlib
import json
import pathlib
import re
import sys

HERE = pathlib.Path(__file__).resolve().parent
WEB = HERE.parent / "Readme" / "Web"
OUTPUT = HERE / "files.js"
WORKER = HERE / "sw.js"
# Not used by the web app: the Mac and Windows reader page.
SKIPPED = {"reader.html"}
SKIPPED_SUFFIXES = {".txt", ".py", ".md"}

paths = [path for root in (HERE, WEB) for path in root.rglob("*")
         if path.is_file() and path not in (OUTPUT, WORKER)
         and path.name not in SKIPPED and path.suffix not in SKIPPED_SUFFIXES
         and not path.name.startswith((".", "LICENSE", "VERSION"))]
names = sorted((("" if path.is_relative_to(HERE) else "../") +
                path.relative_to(HERE if path.is_relative_to(HERE) else HERE.parent).as_posix(), path) for path in paths)
worker = re.sub(r"files\.js\?\w+", "files.js?0", WORKER.read_text())
digest = hashlib.sha256()
for name, contents in [*((name, path.read_bytes()) for name, path in names), ("sw.js", worker.encode())]:
    digest.update(name.encode() + b"\0" + hashlib.sha256(contents).digest())
version = digest.hexdigest()[:12]
worker = worker.replace("files.js?0", f"files.js?{version}")
files = ["./", *(name for name, _ in names)]
text = ("// Made by make_files.py. Don't edit it by hand.\n"
        f"const VERSION = '{version}'\n"
        f"const FILES = {json.dumps(files, indent=4)}\n")
if "--check" in sys.argv:
    sys.exit(0 if OUTPUT.exists() and OUTPUT.read_text() == text and WORKER.read_text() == worker else "pwa/files.js is out of date: run pwa/make_files.py")
OUTPUT.write_text(text)
WORKER.write_text(worker)
