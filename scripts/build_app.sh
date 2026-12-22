#!/bin/bash
# 构建 Dafeiyu.app（大肥鱼管家）
#   ./scripts/build_app.sh               # 本机架构，release
#   UNIVERSAL=1 ./scripts/build_app.sh   # Apple 芯片 + Intel 通用二进制
#   SIGN_IDENTITY="Apple Development: xxx" ./scripts/build_app.sh   # 用固定证书签名（重新构建后无需重新授权完全磁盘访问）
#   GitHub 正式发行请用 ./scripts/make_release.sh --developer-id
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Dafeiyu.app"
# 仅供分发脚本使用。调用方创建空的工作目录并负责随后逐项签名。
if [[ $# -eq 2 && "$1" == "--assemble" && -d "$2" ]]; then
  APP="$2/Dafeiyu.app"
  mkdir "$APP"
elif [[ $# -ne 0 ]]; then
  echo "用法：./scripts/build_app.sh 或 ./scripts/make_release.sh --help" >&2
  exit 2
fi

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi
swift build -c release --product DafeiyuApp ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
swift build -c release --product dafeiyu ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
swift build -c release --product DafeiyuWidgets ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
swift build -c release --product DafeiyuFanHelper ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR=$(swift build -c release --product DafeiyuApp ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)

if [[ ! -f Resources/AppIcon.icns ]]; then
  swift scripts/make_icon.swift Resources/AppIcon.icns
fi

if [[ $# -eq 0 ]]; then rm -rf "$APP"; fi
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

# 风扇控制服务（launchd 守护进程，以 root 运行，只做读写 SMC 这一件事）：App 用 SMAppService 登记，
# 需要用户在 系统设置 › 通用 › 登录项与扩展 里允许。plist 里的 BundleProgram 是相对 App 包的路径。
# 临时签名（ad-hoc）的 App 没有团队 ID，系统不让登记，服务也不接受没有团队签名的连接（见 FanSigning.swift）
mkdir -p "$APP/Contents/Library/LaunchDaemons" "$APP/Contents/Library/HelperTools"
cp "$BIN_DIR/DafeiyuFanHelper" "$APP/Contents/Library/HelperTools/DafeiyuFanHelper"
cp Resources/FanHelper/app.pomelo.cleaner.fanhelper.plist "$APP/Contents/Library/LaunchDaemons/"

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

if [[ $# -ne 0 ]]; then exit 0; fi

# 默认使用临时签名（ad-hoc）。注意：临时签名每次构建都会变化，
# 系统会把它当成“新应用”，需要重新在“完全磁盘访问权限”里勾选一次。
# 先签里面的（小组件扩展带沙盒权限），最后签 App
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none --entitlements Resources/Widgets/DafeiyuWidgets.entitlements "$APPEX"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP/Contents/Helpers/dafeiyu"
# 风扇控制服务：标识固定成 app.pomelo.cleaner.fanhelper（App 按这个标识 + 同一个团队 ID 检查它），开启强化运行时
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none --options runtime \
  --identifier app.pomelo.cleaner.fanhelper "$APP/Contents/Library/HelperTools/DafeiyuFanHelper"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP"

echo "✅ 已生成 ${APP}（$(lipo -archs "${APP}/Contents/MacOS/Dafeiyu")）"
echo "   运行：open \"${APP}\"    安装：cp -R \"${APP}\" /Applications/"
