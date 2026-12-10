#!/bin/bash
# Pomelo 一行安装 / 更新：
#   curl -fsSL https://anrans.github.io/pomelo/install.sh | bash
#
# 做的事情：从 GitHub Releases 下载最新的 Pomelo.zip → 校验 SHA-256 → 安装到 /Applications
# （没有写权限时装到 ~/Applications）→ 打开。
# Pomelo 没有 Apple 开发者签名；用 curl 下载的文件不带“隔离”标记，所以装好可以直接打开，
# 不会出现“无法验证开发者”的拦截。脚本源码：https://github.com/AnranS/pomelo/blob/main/docs/install.sh
set -euo pipefail

BASE="https://github.com/AnranS/pomelo/releases/latest/download"
DEST="${POMELO_INSTALL_DIR:-/Applications}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Pomelo 只支持 macOS / Pomelo only runs on macOS." >&2
  exit 1
fi
major=$(sw_vers -productVersion | cut -d. -f1)
if (( major < 14 )); then
  echo "需要 macOS 14 或更高版本 / Requires macOS 14 or later." >&2
  exit 1
fi
if pgrep -xq Pomelo; then
  echo "Pomelo 正在运行：请先点菜单栏 Pomelo 面板底部的“退出”（或按 ⌥⌘Q），再重新运行安装命令。" >&2
  echo "Pomelo is running: quit it from the menu bar panel (退出) or with ⌥⌘Q, then run this again." >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "→ 下载 Pomelo / Downloading Pomelo…"
curl -fL --progress-bar "$BASE/Pomelo.zip" -o "$TMP/Pomelo.zip"
curl -fsSL "$BASE/SHA256SUMS.txt" -o "$TMP/SHA256SUMS.txt"

echo "→ 校验 / Verifying checksum…"
(cd "$TMP" && grep " Pomelo.zip\$" SHA256SUMS.txt | shasum -a 256 -c -)

ditto -x -k "$TMP/Pomelo.zip" "$TMP/unpacked"
if [[ ! -d "$TMP/unpacked/Pomelo.app" ]]; then
  echo "安装包内容异常 / Unexpected archive contents." >&2
  exit 1
fi

if [[ ! -w "$DEST" ]]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi

echo "→ 安装到 / Installing to $DEST"
rm -rf "$DEST/Pomelo.app"
ditto "$TMP/unpacked/Pomelo.app" "$DEST/Pomelo.app"
xattr -dr com.apple.quarantine "$DEST/Pomelo.app" 2>/dev/null || true

echo "✅ 已安装 / Installed: $DEST/Pomelo.app"
echo "   首次运行请在 系统设置 › 隐私与安全性 › 完全磁盘访问权限 中添加 Pomelo。"
echo "   On first run, add Pomelo under System Settings › Privacy & Security › Full Disk Access."
if [[ -z "${POMELO_NO_OPEN:-}" ]]; then
  open "$DEST/Pomelo.app"
fi
