#!/bin/bash
# Local builds are always ad hoc. Only explicit distribution commands contact Apple.
set -euo pipefail
cd "$(dirname "$0")/.."
case "${1:-}" in
  generate|test|preflight|archive|export|upload) MODE=$1 ;;
  *) echo "Usage: ./scripts/store.sh generate|test|preflight|archive|export|upload" >&2; exit 2 ;;
esac
read_version() {
  /usr/libexec/PlistBuddy -c "Print $1" Resources/Info.plist
}
export DAFEIYU_VERSION=$(read_version CFBundleShortVersionString)
export DAFEIYU_BUILD=$(read_version CFBundleVersion)
[[ "$DAFEIYU_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ && "$DAFEIYU_BUILD" =~ ^[0-9]+$ ]] || exit 2
STORE_ID=${STORE_BUNDLE_ID:-app.pomelo.cleaner.store}
[[ "$STORE_ID" =~ ^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+$ && "$STORE_ID" != app.pomelo.cleaner ]] || exit 2
export DAFEIYU_STORE_ID="$STORE_ID"

command -v xcodegen >/dev/null || { echo '需要 XcodeGen，请先安装 xcodegen。' >&2; exit 1; }
xcodegen generate --spec Store/project.yml --quiet
if [[ "$MODE" == generate ]]; then exit 0; fi

ROOT="$PWD/build/store"
mkdir -p "$ROOT"
COMMON=(-project Store/DafeiyuStore.xcodeproj -scheme DafeiyuStore -derivedDataPath "$ROOT/DerivedData")
LOCAL=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=)
if [[ "$MODE" == test ]]; then
  xcodebuild "${COMMON[@]}" -destination "platform=macOS,arch=$(uname -m)" -configuration Debug \
    "${LOCAL[@]}" ENABLE_HARDENED_RUNTIME=NO test
  exit 0
fi
if [[ "$MODE" == preflight ]]; then
  SIGNING=("${LOCAL[@]}")
else
  [[ "${TEAM_ID:-}" =~ ^[A-Z0-9]{10}$ ]] || { echo '请设置付费开发团队的 10 位 TEAM_ID。' >&2; exit 2; }
  SIGNING=(CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$TEAM_ID" -allowProvisioningUpdates)
fi
WORK=$(mktemp -d "$ROOT/$MODE-$DAFEIYU_VERSION-$DAFEIYU_BUILD-XXXXXXXX")
ARCHIVE="$WORK/Dafeiyu.xcarchive"
echo "Store $MODE → $WORK"
xcodebuild "${COMMON[@]}" -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$ARCHIVE" "${SIGNING[@]}" ONLY_ACTIVE_ARCH=NO 'ARCHS=arm64 x86_64' \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO archive | tee "$WORK/archive.log"
APP="$ARCHIVE/Products/Applications/Dafeiyu.app"
python3 scripts/verify_store.py "$APP" "$MODE"
echo "$ARCHIVE"
case "$MODE" in
  preflight) echo '沙盒演练通过。该归档为临时签名，不能提交。'; exit 0 ;;
  archive) exit 0 ;;
esac

# Export from the very archive that passed the Store checks. Upload does not
# request App Review, accept agreements or change pricing / availability.
cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>$MODE</string>
    <key>teamID</key><string>$TEAM_ID</string>
    <key>signingStyle</key><string>automatic</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$WORK/export" \
  -exportOptionsPlist "$WORK/ExportOptions.plist" -allowProvisioningUpdates | tee "$WORK/export.log"
if [[ "$MODE" == export ]]; then
  pkgutil --check-signature "$WORK"/export/*.pkg
fi
