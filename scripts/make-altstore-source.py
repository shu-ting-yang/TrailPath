#!/usr/bin/env python3
"""Write altstore.json (AltStore/SideStore source) for the latest IPA release."""
import json, os, sys, datetime

version = os.environ["VERSION"]          # e.g. 1.0.42
build = os.environ["BUILD"]              # e.g. 42
size = int(os.environ["SIZE"])           # IPA size in bytes
repo = os.environ.get("REPO", "shu-ting-yang/TrailPath")
date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
download = f"https://github.com/{repo}/releases/download/build-{build}/TrailPath.ipa"
icon = f"https://raw.githubusercontent.com/{repo}/main/TrailPath/TrailPathAssets.xcassets/AppIcon.appiconset/AppIcon.png"

source = {
    "name": "TrailPath",
    "identifier": "com.shuting.trailpath.source",
    "subtitle": "Private TrailPath builds for SideStore",
    "description": "Automatic builds of TrailPath from the main branch.",
    "iconURL": icon,
    "apps": [{
        "name": "TrailPath",
        "bundleIdentifier": "com.shuting.trailpath",
        "developerName": "Shuting Yang",
        "subtitle": "Ultramarathon training planner",
        "localizedDescription": "Private TrailPath build. Refresh in SideStore before the 7-day expiry.",
        "iconURL": icon,
        "tintColor": "2E7D32",
        "category": "health-fitness",
        "versions": [{
            "version": version,
            "buildVersion": build,
            "date": date,
            "localizedDescription": f"Automatic build {build} from main.",
            "downloadURL": download,
            "size": size,
            "minOSVersion": "17.0",
        }],
        "appPermissions": {
            "entitlements": ["com.apple.developer.healthkit"],
            "privacy": {
                "NSHealthShareUsageDescription": "Read your logged menstrual flow and workouts to personalize training and recovery.",
                "NSCalendarsFullAccessUsageDescription": "Read and update the training events you choose to sync."
            }
        }
    }],
    "news": []
}
out = sys.argv[1] if len(sys.argv) > 1 else "altstore.json"
with open(out, "w") as f:
    json.dump(source, f, indent=2)
    f.write("\n")
print(f"Wrote {out}: version {version} build {build} size {size}")
