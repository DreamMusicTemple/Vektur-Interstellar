#!/usr/bin/env python3
"""Prints 'IPHONE_ID=… IPHONE_NAME=… IPAD_ID=… IPAD_NAME=…' for the newest available iOS simulators."""
import json, re, subprocess
data = json.loads(subprocess.run(["xcrun", "simctl", "list", "devices", "available", "-j"], capture_output=True, text=True, check=True).stdout)
def ver(rt):
    m = re.search(r"iOS-(\d+)-(\d+)", rt); return (int(m.group(1)), int(m.group(2))) if m else (0, 0)
runtimes = sorted((rt for rt in data["devices"] if "iOS" in rt and data["devices"][rt]), key=ver, reverse=True)
def pick(prefs):
    for rt in runtimes:
        devs = data["devices"][rt]
        for pref in prefs:
            for d in devs:
                if re.search(pref, d["name"]): return d, rt
    raise SystemExit(f"no simulator matching {prefs}")
iphone, rt1 = pick([r"^iPhone \d+ Pro$", r"^iPhone \d+$", r"^iPhone"])
ipad, rt2 = pick([r"^iPad Pro 13", r"^iPad Pro", r"^iPad Air", r"^iPad"])
def label(d, rt): return f"{d['name']} (iOS {'.'.join(map(str, ver(rt)))})"
print(f"IPHONE_ID={iphone['udid']}"); print(f"IPHONE_NAME={label(iphone, rt1)}")
print(f"IPAD_ID={ipad['udid']}"); print(f"IPAD_NAME={label(ipad, rt2)}")
