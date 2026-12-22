#!/bin/bash
# 打发布包：Apple 芯片 + Intel 通用版。--developer-id 签名、公证，--preflight 离线演练。
#   ./scripts/make_release.sh
# 无参数保留原本的本地打包方式，产物在 build/release/：Dafeiyu.dmg、Dafeiyu.zip、SHA256SUMS.txt
# 文件名不带版本号，这样 https://github.com/AnranS/dafeiyu-butler/releases/latest/download/Dafeiyu.zip 永远指向最新版
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 0 ]]; then
  exec python3 scripts/developer_id.py "$@"
fi

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
OUT="build/release"
APP="build/Dafeiyu.app"

UNIVERSAL=1 ./scripts/build_app.sh

# 发布包里不能带本机路径（用户名）
for bin in "$APP"/Contents/MacOS/* "$APP"/Contents/Helpers/* "$APP"/Contents/Library/HelperTools/*; do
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
ditto -c -k --keepParent "$APP" "$OUT/Dafeiyu.zip"

# dmg：拖到“应用程序”安装
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Dafeiyu.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "大肥鱼管家 $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/Dafeiyu.dmg"

(cd "$OUT" && shasum -a 256 Dafeiyu.dmg Dafeiyu.zip > SHA256SUMS.txt)

echo "✅ 大肥鱼管家 ${VERSION}（$(lipo -archs "$APP/Contents/MacOS/Dafeiyu")）"
ls -lh "$OUT"
cat "$OUT/SHA256SUMS.txt"
