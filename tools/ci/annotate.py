#!/usr/bin/env python3
"""Turn compiler errors in a build log into GitHub annotations.

    annotate.py LOG START END

Prints `::error file=…,line=…,col=…::message` for unique errors START..END-1
(GitHub shows at most 10 error annotations per step, so the workflow calls
this in slices). Paths are made relative to the repository. The first slice
also reports the total count as a notice.
"""
import os, re, sys

log, start, end = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
root = os.environ.get("GITHUB_WORKSPACE", os.getcwd()).rstrip("/") + "/"
pat = re.compile(r"^(\S[^:\n]*\.(?:swift|cpp|hpp|h|mm|m|c|inc|metal)):(\d+):(\d+): (?:fatal )?error: (.*)$")
ansi = re.compile(r"\x1b\[[0-9;]*m")
seen, errors = set(), []
try:
    lines = open(log, errors="replace").read().splitlines()
except FileNotFoundError:
    lines = []
for i, line in enumerate(lines):
    line = ansi.sub("", line)
    m = pat.match(line.strip())
    if m:
        path, ln, col, msg = m.groups()
        key = (path, ln, msg)
        if key in seen:
            continue
        seen.add(key)
        rel = re.sub(r"^/Users/runner/work/[^/]+/[^/]+/", "", path.replace(root, ""))
        errors.append((rel, ln, col, msg))
    elif re.match(r"^(error|ld|clang): .*error", line.strip()) or line.strip().startswith("error: "):
        msg = line.strip()
        # Xcode prints the details of some errors (e.g. the two bundle IDs it
        # compared) on the lines that follow; keep them with the message.
        tail = [ansi.sub("", l).strip() for l in lines[i + 1:i + 5]]
        tail = [l for l in tail if l and not l.startswith(("/", "**", "error:", "warning:"))][:3]
        if tail:
            msg += " | " + " | ".join(tail)
        if msg not in seen:
            seen.add(msg)
            errors.append((None, None, None, msg))

def esc(s):
    return s.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")

if start == 0:
    print(f"::notice::{len(errors)} unique compiler error(s) in {os.path.basename(log)}")
for path, ln, col, msg in errors[start:end]:
    if path:
        print(f"::error file={path},line={ln},col={col}::{esc(msg)}")
    else:
        print(f"::error::{esc(msg[:900])}")
