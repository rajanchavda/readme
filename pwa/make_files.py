#!/usr/bin/env python3
"""Writes pwa/files.js: every file the web app needs offline, and a version made from their contents.

Run it after changing anything in pwa/ or Readme/Web/. With --check it only says whether it's up to date.
"""
import hashlib
import json
import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
WEB = HERE.parent / "Readme" / "Web"
OUTPUT = HERE / "files.js"
# Not used by the web app: the Mac and Windows reader page, and fonts it doesn't offer.
SKIPPED = {"reader.html", "Fraunces.ttf", "Literata.ttf", "Literata-Italic.ttf"}
SKIPPED_SUFFIXES = {".txt", ".py", ".md"}

paths = [path for root in (HERE, WEB) for path in root.rglob("*")
         if path.is_file() and path not in (OUTPUT, HERE / "sw.js")
         and path.name not in SKIPPED and path.suffix not in SKIPPED_SUFFIXES
         and not path.name.startswith((".", "LICENSE", "VERSION"))]
names = sorted((("" if path.is_relative_to(HERE) else "../") +
                path.relative_to(HERE if path.is_relative_to(HERE) else HERE.parent).as_posix(), path) for path in paths)
digest = hashlib.sha256()
for name, path in [*names, ("sw.js", HERE / "sw.js")]:
    digest.update(name.encode() + b"\0" + hashlib.sha256(path.read_bytes()).digest())
files = ["./", *(name for name, _ in names)]
text = ("// Made by make_files.py. Don't edit it by hand.\n"
        f"const VERSION = '{digest.hexdigest()[:12]}'\n"
        f"const FILES = {json.dumps(files, indent=4)}\n")
if "--check" in sys.argv:
    sys.exit(0 if OUTPUT.exists() and OUTPUT.read_text() == text else "pwa/files.js is out of date: run pwa/make_files.py")
OUTPUT.write_text(text)
