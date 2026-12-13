#!/bin/bash
# 构建 Dafeiyu.app（大肥鱼管家）
#   ./scripts/build_app.sh               # 本机架构，release
#   UNIVERSAL=1 ./scripts/build_app.sh   # Apple 芯片 + Intel 通用二进制
#   SIGN_IDENTITY="Apple Development: xxx" ./scripts/build_app.sh   # 用固定证书签名（重新构建后无需重新授权完全磁盘访问）
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Dafeiyu.app"

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi
swift build -c release --product DafeiyuApp ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
swift build -c release --product dafeiyu ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
swift build -c release --product DafeiyuWidgets ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR=$(swift build -c release --product DafeiyuApp ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)

if [[ ! -f Resources/AppIcon.icns ]]; then
  swift scripts/make_icon.swift Resources/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN_DIR/DafeiyuApp" "$APP/Contents/MacOS/Dafeiyu"
# 命令行工具（除 trash 外只读；--json 供脚本和其他工具读取扫描结果；mcp 给 AI 工具用）
cp "$BIN_DIR/dafeiyu" "$APP/Contents/Helpers/dafeiyu"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# 界面语言（简体中文 / English）和本地化的 App 名称
cp -R Resources/Localization/*.lproj "$APP/Contents/Resources/"
# Geist / Geist Mono 字体（SIL OFL 1.1，许可证随字体一起复制），运行时由 PomeloFonts 注册
mkdir -p "$APP/Contents/Resources/Fonts"
cp Resources/Fonts/*.woff2 Resources/Fonts/OFL-*.txt "$APP/Contents/Resources/Fonts/"
printf 'APPL????' > "$APP/Contents/PkgInfo"
# 大肥鱼头像和干饭图（桌面小组件、小组件预览用）
cp Resources/Widgets/*.png "$APP/Contents/Resources/"

# 桌面小组件（WidgetKit 扩展）：在沙盒里运行，只能读 App 写的快照目录（权限见 Resources/Widgets/DafeiyuWidgets.entitlements）
APPEX="$APP/Contents/PlugIns/DafeiyuWidgets.appex"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
cp "$BIN_DIR/DafeiyuWidgets" "$APPEX/Contents/MacOS/DafeiyuWidgets"
cp Resources/Widgets/Info.plist "$APPEX/Contents/Info.plist"
for key in CFBundleShortVersionString CFBundleVersion; do
  value=$(/usr/libexec/PlistBuddy -c "Print $key" Resources/Info.plist)
  /usr/libexec/PlistBuddy -c "Set $key $value" "$APPEX/Contents/Info.plist"
done
cp -R Resources/Localization/*.lproj "$APPEX/Contents/Resources/"
cp Resources/Widgets/*.png "$APPEX/Contents/Resources/"

# 默认使用临时签名（ad-hoc）。注意：临时签名每次构建都会变化，
# 系统会把它当成“新应用”，需要重新在“完全磁盘访问权限”里勾选一次。
# 先签里面的（小组件扩展带沙盒权限），最后签 App
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none --entitlements Resources/Widgets/DafeiyuWidgets.entitlements "$APPEX"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP/Contents/Helpers/dafeiyu"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP"

echo "✅ 已生成 ${APP}（$(lipo -archs "${APP}/Contents/MacOS/Dafeiyu")）"
echo "   运行：open \"${APP}\"    安装：cp -R \"${APP}\" /Applications/"
