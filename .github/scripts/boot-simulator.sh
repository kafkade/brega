#!/usr/bin/env bash
# Starts booting a simulator in the background and prints its UDID: the one named $1, or any
# iPhone when $1 is empty, on the newest iOS that the selected Xcode supports (26 or later).
# Wait for it later with `xcrun simctl bootstatus <udid> -b`.
set -euo pipefail

log="${RUNNER_TEMP:-/tmp}/simulator-boot.log"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
udid=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name, sdk = sys.argv[1], [int(p) for p in sys.argv[2].split(".")]
runtimes = json.load(sys.stdin)["devices"]
version = lambda r: [int(p) for p in r.rsplit("iOS-", 1)[1].split("-")]
ios = [r for r in runtimes if ".SimRuntime.iOS-" in r and [26] <= version(r) <= sdk]
for runtime in sorted(ios, key=version, reverse=True):
    # A booted one if there is one, so the choice is the same each run on a reused Mac.
    found = sorted((d for d in runtimes[runtime]
                    if (d["name"] == name if name else d["name"].startswith("iPhone"))),
                   key=lambda d: (d["state"] != "Booted", d["name"], d["udid"]))
    if found:
        print(found[0]["udid"])
        sys.exit()
wanted = name or "iPhone"
sys.exit(f"No {wanted} simulator on iOS 26 to {sys.argv[2]}; runtimes: {sorted(runtimes)}")
' "${1:-}" "$sdk")
echo "Booting ${1:-an iPhone} $udid (iOS SDK $sdk)" >&2
nohup xcrun simctl bootstatus "$udid" -b > "$log" 2>&1 &
echo "$udid"
