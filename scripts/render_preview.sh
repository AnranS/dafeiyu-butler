#!/bin/bash
# 调试渲染：把调试版装进一个独立的测试包（bundle id app.dafeiyu.l10ntest，不碰正式 App 的偏好设置），
# 把指定页面渲染成 PNG（深色、浅色、滚动到中间和底部各一张），然后清理测试包。
#   用法：scripts/render_preview.sh <输出目录> <zh|en> <页面…>
#   页面：AppSection 的名字（junk、monitor、aiUsage、speedTest……），或 popover、site、widgets-sample、settings-general……
#   例：scripts/render_preview.sh /tmp/shots en speedTest popover
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -ge 3 ] || { sed -n 2,6p "$0"; exit 1; }
OUT="$1"
LANG_CODE="$2"
shift 2
TEST_ID=app.dafeiyu.l10ntest

swift build --product DafeiyuApp
BIN=$(swift build --product DafeiyuApp --show-bin-path)
WORK=$(mktemp -d /tmp/dfy-render.XXXXXX)
APP="$WORK/DafeiyuPreview.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
  defaults delete "$TEST_ID" >/dev/null 2>&1 || true
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN/DafeiyuApp" "$APP/Contents/MacOS/Dafeiyu"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TEST_ID" "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/Localization/*.lproj "$APP/Contents/Resources/"
cp Resources/Fonts/*.woff2 "$APP/Contents/Resources/Fonts/"
cp Resources/Widgets/*.png "$APP/Contents/Resources/"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1

mkdir -p "$OUT"
case "$LANG_CODE" in en*) L=en ;; *) L=zh-Hans ;; esac
"$APP/Contents/MacOS/Dafeiyu" -AppleLanguages "($L)" -PomeloBackgroundTest -PomeloRenderPages "$OUT" "$@"
ls "$OUT"
