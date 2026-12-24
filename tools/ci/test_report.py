#!/usr/bin/env python3
"""test_report.py DEVICE LOG XCRESULT — summarise a simulator test run as GitHub annotations.
One notice with pass/fail counts and the VI-RESULT lines the tests print, one error per failing test,
and a notice with the performance measurements when xcresulttool can read them."""
import json, re, subprocess, sys
device, log, bundle = sys.argv[1], sys.argv[2], sys.argv[3]
esc = lambda s: s.replace("%", "%25").replace("\r", "").replace("\n", "%0A")

def xcresult(*args):
    try:
        out = subprocess.run(["xcrun", "xcresulttool", "get", "test-results", *args, "--path", bundle],
                             capture_output=True, text=True, timeout=120)
        return json.loads(out.stdout) if out.returncode == 0 and out.stdout.strip() else None
    except Exception:
        return None

text = open(log, errors="replace").read()
results = []
for m in re.finditer(r"VI-RESULT (.+)", text):
    r = m.group(1).strip()
    if r not in results: results.append(r)

summary = xcresult("summary")
cases = re.findall(r"Test Case '-\[(\S+) (\S+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)", text)
if summary:
    counts = f"{summary.get('passedTests', 0)} passed, {summary.get('failedTests', 0)} failed, {summary.get('skippedTests', 0)} skipped of {summary.get('totalTestCount', 0)}"
    failures = [(f.get("testName", "?"), f.get("failureText", "")) for f in summary.get("testFailures", [])]
else:
    p = sum(1 for c in cases if c[2] == "passed"); f = sum(1 for c in cases if c[2] == "failed"); s = sum(1 for c in cases if c[2] == "skipped")
    counts = f"{p} passed, {f} failed, {s} skipped (from the log)"
    failures = []
    for m in re.finditer(r"^(.*?): error: -\[(\S+) (\S+)\] : (.+)$", text, re.M):
        failures.append((m.group(3), m.group(4)))

timings = sorted(((float(c[3]), c[1]) for c in cases), reverse=True)[:5]
body = [f"{device}: {counts}", ""] + results
if timings: body += ["", "slowest: " + ", ".join(f"{n} {t:.1f}s" for t, n in timings)]
print(f"::notice title=Simulator tests — {device}::{esc(chr(10).join(body))}")
for name, msg in failures[:10]:
    print(f"::error title=Failed on {device}: {name}::{esc(msg[:900])}")

metrics = xcresult("metrics")
if metrics:
    lines = []
    for t in metrics if isinstance(metrics, list) else metrics.get("tests", []):
        name = t.get("testIdentifier", t.get("testName", "?")).split("/")[-1]
        for run in t.get("testRuns", [t]):
            for mm in run.get("metrics", []):
                vals = mm.get("measurements", [])
                if vals:
                    lines.append(f"{name}: {mm.get('displayName', mm.get('identifier', '?'))} avg {sum(vals)/len(vals):.3f} {mm.get('unitOfMeasurement', '')}")
    if lines:
        print(f"::notice title=Performance — {device}::{esc(chr(10).join(lines[:20]))}")
if "** TEST FAILED **" in text or (summary and summary.get("failedTests", 0) > 0):
    sys.exit(1)
