"""Verify the signed Mac release before installing it.

Run with python3 tests/check-mac-app-group.py "/path/to/Tracker Dashboard.app".
A valid signature alone does not ensure macOS authorizes shared container access.
"""
import plistlib
import subprocess
import sys
from pathlib import Path


def check(app):
    group = "group.com.chriskremer.tracker"
    key = "com.apple.security.application-groups"
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    for bundle in (app, app / "Contents/PlugIns/TrackerDashboardWidgets.appex"):
        signed = plistlib.loads(subprocess.check_output(
            ["codesign", "-d", "--entitlements", "-", "--xml", bundle]))
        profile = plistlib.loads(subprocess.check_output(
            ["security", "cms", "-D", "-i", bundle / "Contents/embedded.provisionprofile"]))
        for source, entitlements in (("signature", signed), ("profile", profile["Entitlements"])):
            if group not in entitlements.get(key, []):
                raise SystemExit(f"{bundle.name} {source} is missing {group}")
        print(f"{bundle.name} signature and profile both include {group}")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
