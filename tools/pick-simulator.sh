#!/usr/bin/env bash
# Prints the UDID of the newest available iPhone simulator (or iPad with $1 = ipad).
kind=${1:-iphone}
xcrun simctl list devices available -j | python3 -c '
import json, re, sys
kind = sys.argv[1]
devs = []
for runtime, items in json.load(sys.stdin)["devices"].items():
    if "iOS" not in runtime:
        continue
    ver = [int(x) for x in re.findall(r"\d+", runtime.split("iOS")[-1])]
    for d in items:
        n = d["name"]
        if (kind == "ipad") == n.startswith("iPad") and (n.startswith("iPhone") or n.startswith("iPad")):
            devs.append((ver, "Pro Max" in n or "Pro 13" in n, n, d["udid"]))
devs.sort()
print(devs[-1][3] if devs else "")
' "$kind"
