#!/bin/bash
# 打发布包：Apple 芯片 + Intel 通用版，临时签名（ad-hoc）
#   ./scripts/make_release.sh
# 产物在 build/release/：Pomelo.dmg、Pomelo.zip、SHA256SUMS.txt
# 文件名不带版本号，这样 https://github.com/AnranS/pomelo/releases/latest/download/Pomelo.zip 永远指向最新版
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
OUT="build/release"
APP="build/Pomelo.app"

UNIVERSAL=1 ./scripts/build_app.sh

# 发布包里不能带本机路径（用户名）
for bin in "$APP"/Contents/MacOS/*; do
  if strings -a "$bin" | grep -E "/Users/" | grep -vqE "^/Users/Shared"; then
    echo "❌ $bin 里包含本机路径：" >&2
    strings -a "$bin" | grep -E "/Users/" | grep -vE "^/Users/Shared" >&2
    exit 1
  fi
done
codesign --verify --strict "$APP"

rm -rf "$OUT"
mkdir -p "$OUT"

# zip：给一行安装命令用（ditto 保留签名与扩展属性）
ditto -c -k --keepParent "$APP" "$OUT/Pomelo.zip"

# dmg：拖到“应用程序”安装
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Pomelo.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Pomelo $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Pomelo.dmg"

(cd "$OUT" && shasum -a 256 Pomelo.dmg Pomelo.zip > SHA256SUMS.txt)

echo "✅ Pomelo ${VERSION}（$(lipo -archs "$APP/Contents/MacOS/Pomelo")）"
ls -lh "$OUT"
cat "$OUT/SHA256SUMS.txt"
