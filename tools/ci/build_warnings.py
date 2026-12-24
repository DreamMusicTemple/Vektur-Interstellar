#!/usr/bin/env python3
"""build_warnings.py LOG LABEL [START END] — turn compiler / static-analyzer warnings in an xcodebuild log into
GitHub annotations (unique, repository files only), plus one notice with the total. GitHub shows at most 10
warnings per step, so call it in slices for more."""
import os, re, sys
log, label = sys.argv[1], sys.argv[2]
start, end = (int(sys.argv[3]), int(sys.argv[4])) if len(sys.argv) > 4 else (0, 10)
root = os.environ.get("GITHUB_WORKSPACE", os.getcwd()).rstrip("/") + "/"
pat = re.compile(r"^(/[^:\n]+):(\d+):(\d+): warning: (.+)$")
seen, items = set(), []
try:
    text = open(log, errors="replace").read().splitlines()
except FileNotFoundError:
    print(f"::notice title={label}::no log"); sys.exit(0)
for line in text:
    m = pat.match(line.strip())
    if not m or not m.group(1).startswith(root): continue
    path, ln, col, msg = m.group(1)[len(root):], m.group(2), m.group(3), m.group(4)
    key = (path, ln, msg)
    if key in seen: continue
    seen.add(key); items.append((path, ln, col, msg))
for path, ln, col, msg in items[start:end]:
    print(f"::warning file={path},line={ln},col={col},title={label}::{msg}")
if start == 0:
    print(f"::notice title={label}::{len(items)} unique warning(s) in project files")
