#!/bin/bash
# 构建 Pomelo.app
#   ./scripts/build_app.sh               # 本机架构，release
#   UNIVERSAL=1 ./scripts/build_app.sh   # Apple 芯片 + Intel 通用二进制
#   SIGN_IDENTITY="Apple Development: xxx" ./scripts/build_app.sh   # 用固定证书签名（重新构建后无需重新授权完全磁盘访问）
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Pomelo.app"

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi
swift build -c release --product Pomelo ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
swift build -c release --product pomelo-cli ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR=$(swift build -c release --product Pomelo ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)

if [[ ! -f Resources/AppIcon.icns ]]; then
  swift scripts/make_icon.swift Resources/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Pomelo" "$APP/Contents/MacOS/Pomelo"
# 命令行工具（除 trash 外只读；--json 供脚本和其他工具读取扫描结果）
cp "$BIN_DIR/pomelo-cli" "$APP/Contents/MacOS/pomelo-cli"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Geist / Geist Mono 字体（SIL OFL 1.1，许可证随字体一起复制），运行时由 PomeloFonts 注册
mkdir -p "$APP/Contents/Resources/Fonts"
cp Resources/Fonts/*.woff2 Resources/Fonts/OFL-*.txt "$APP/Contents/Resources/Fonts/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# 默认使用临时签名（ad-hoc）。注意：临时签名每次构建都会变化，
# 系统会把它当成“新应用”，需要重新在“完全磁盘访问权限”里勾选一次。
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP/Contents/MacOS/pomelo-cli"
codesign --force --sign "${SIGN_IDENTITY:--}" --timestamp=none "$APP"

echo "✅ 已生成 ${APP}（$(lipo -archs "${APP}/Contents/MacOS/Pomelo")）"
echo "   运行：open \"${APP}\"    安装：cp -R \"${APP}\" /Applications/"
