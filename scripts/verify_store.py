"""Validate the built app before an Xcode distribution export or upload."""
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


def check(condition, message):
    if not condition:
        raise SystemExit("Store validation failed: " + message)


def verify(app, local):
    contents = app / "Contents"
    resources = contents / "Resources"
    exe = contents / "MacOS/Dafeiyu"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    bundle_id = os.environ["DAFEIYU_STORE_ID"]
    check(bundle_id != "app.pomelo.cleaner" and info["CFBundleIdentifier"] == bundle_id, "bundle identifier")
    check(info["CFBundleVersion"] == os.environ["DAFEIYU_BUILD"] and
          info["CFBundleShortVersionString"] == os.environ["DAFEIYU_VERSION"], "version")
    check(info["LSApplicationCategoryType"] == "public.app-category.utilities", "category")
    check(info["LSMinimumSystemVersion"] == "14.0", "macOS target")
    check((resources / info["CFBundleIconFile"]).is_file(), "missing icon")
    for locale in ("zh-Hans", "en"):
        check((resources / (locale + ".lproj") / "InfoPlist.strings").is_file(), "missing " + locale)
    privacy = plistlib.loads((resources / "PrivacyInfo.xcprivacy").read_bytes())
    check(not privacy["NSPrivacyTracking"] and not privacy["NSPrivacyCollectedDataTypes"], "privacy manifest")
    check({p for p in contents.rglob("*") if p.is_file() and os.access(p, os.X_OK)} == {exe},
          "unexpected executable")
    for path in ("Helpers", "PlugIns", "Library/LaunchDaemons", "Library/HelperTools", "XPCServices"):
        check(not (contents / path).exists(), "unexpected " + path)
    subprocess.run(["codesign", "--verify", "--strict", "--deep", "--all-architectures", app], check=True)
    arches = set(subprocess.check_output(["lipo", "-archs", exe], text=True).split())
    check(arches == {"arm64", "x86_64"}, "expected Apple silicon and Intel")
    check("/PrivateFrameworks/" not in subprocess.check_output(["otool", "-L", exe], text=True),
          "private framework")
    baseline = {"com.apple.security.app-sandbox": True, "com.apple.security.files.user-selected.read-write": True}
    for arch in sorted(arches):
        output = subprocess.run(["codesign", "--display", "--verbose=4", "--arch", arch,
                                 "--entitlements", "-", "--xml", app], capture_output=True, check=True)
        desc = output.stderr.decode()
        check(re.search(r"(?m)^CodeDirectory .*flags=.*\bruntime\b", desc), arch + " Hardened Runtime")
        entitlements = plistlib.loads(output.stdout)
        if local:
            check("Signature=adhoc" in desc, "unexpected identity in preflight")
        else:
            team = os.environ["TEAM_ID"]
            check(f"TeamIdentifier={team}" in desc.splitlines() and "Signature=adhoc" not in desc,
                  "wrong signing team")
            for key, expected in (("com.apple.developer.team-identifier", team),
                                  ("com.apple.application-identifier", team + "." + bundle_id)):
                if key in entitlements:
                    check(entitlements.pop(key) == expected, "wrong " + key)
        check(entitlements == baseline, f"{arch} permissions {entitlements}")
    print(f"{bundle_id}  {info['CFBundleShortVersionString']} ({info['CFBundleVersion']})  "
          "arm64 + x86_64  sandbox + user-selected read/write  OK")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), sys.argv[2] == "preflight")
