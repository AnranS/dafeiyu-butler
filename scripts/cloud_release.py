"""Build the GitHub ZIP with Xcode cloud signing. No App Store submission or GitHub writes."""
import argparse
from datetime import datetime, timezone
import os
from pathlib import Path
import plistlib
import re
import tempfile

from developer_id import BUNDLE_ID, check_cli, output, require, run, sign_app, verify_app


def submit(work, team, identity, version, build):
    archive = work / "Dafeiyu.xcarchive"
    apps = archive / "Products/Applications"
    apps.mkdir(parents=True)
    print(f"Building {version} ({build}) in {work}", flush=True)
    with (work / "build.log").open("wb") as log:
        run("./scripts/build_app.sh", "--assemble", apps, env=dict(os.environ, UNIVERSAL="1"),
            stdout=log, stderr=log)
    app = apps / "Dafeiyu.app"
    sign_app(app, identity)
    run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)
    details = run("codesign", "-dvv", app, capture_output=True).stderr.decode().splitlines()
    require(f"TeamIdentifier={team}" in details and f"Authority={identity}" in details,
            "Development identity does not match the specified team")
    arches = output("lipo", "-archs", app / "Contents/MacOS/Dafeiyu").decode().split()
    require(set(arches) == {"arm64", "x86_64"}, "Missing architecture")
    check_cli(app, version)
    metadata = dict(ArchiveVersion=2, CreationDate=datetime.now(timezone.utc).replace(tzinfo=None),
                    Name="Dafeiyu", SchemeName="Dafeiyu",
                    ApplicationProperties=dict(ApplicationPath="Applications/Dafeiyu.app", Architectures=arches,
                                               CFBundleIdentifier=BUNDLE_ID, CFBundleShortVersionString=version,
                                               CFBundleVersion=build, SigningIdentity=identity, Team=team))
    (archive / "Info.plist").write_bytes(plistlib.dumps(metadata))
    options = dict(method="developer-id", destination="upload", signingStyle="automatic", teamID=team,
                   manageAppVersionAndBuildNumber=False)
    config = work / "upload.plist"
    config.write_bytes(plistlib.dumps(options))
    run("xcodebuild", "-exportArchive", "-archivePath", archive, "-exportOptionsPlist", config,
        "-exportPath", work / "upload", "-allowProvisioningUpdates")
    print(f"After notarization: python3 -B scripts/cloud_release.py --finish {work}")


def finish(work, team, version, build):
    archive = work / "Dafeiyu.xcarchive"
    meta = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
    require(meta["Team"] == team and meta["CFBundleIdentifier"] == BUNDLE_ID and
            (meta["CFBundleShortVersionString"], meta["CFBundleVersion"]) == (version, build),
            "Archive does not match this version or team")
    release = work / "release"
    require(not release.exists(), "Release already exists")
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        stage = Path(tmp)
        run("xcodebuild", "-exportNotarizedApp", "-archivePath", archive, "-exportPath", stage / "export")
        app = stage / "export/Dafeiyu.app"
        pending = stage / "pending"
        pending.mkdir()
        zipfile = pending / "Dafeiyu.zip"
        run("ditto", "-c", "-k", "--keepParent", app, zipfile)
        run("ditto", "-x", "-k", zipfile, stage / "restored")
        restored = stage / "restored/Dafeiyu.app"
        verify_app(restored, team, version, build)
        run("xcrun", "stapler", "validate", restored)
        run("spctl", "--assess", "--type", "execute", "--verbose=2", restored)
        check_cli(restored, version)
        (pending / "SHA256SUMS.txt").write_bytes(output("shasum", "-a", "256", zipfile.name, cwd=pending))
        run("shasum", "-a", "256", "-c", "SHA256SUMS.txt", cwd=pending)
        pending.rename(release)
    print(release)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--submit", action="store_true", help="Build and submit to Apple for notarization")
    mode.add_argument("--finish", type=Path, help="Export a notarized build from the specified work directory")
    args = parser.parse_args()
    team = os.environ.get("TEAM_ID", "")
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Set TEAM_ID")
    metadata = plistlib.loads(Path("Resources/Info.plist").read_bytes())
    version, build = metadata["CFBundleShortVersionString"], metadata["CFBundleVersion"]
    if args.submit:
        identity = os.environ.get("SIGN_IDENTITY", "")
        require(identity.startswith("Apple Development: "), "Set SIGN_IDENTITY to the full development identity name")
        root = Path("build") / ("v" + version)
        root.mkdir(parents=True, exist_ok=True)
        submit(Path(tempfile.mkdtemp(dir=root, prefix="developer-cloud-")).resolve(), team, identity, version, build)
    else:
        finish(args.finish.resolve(), team, version, build)
