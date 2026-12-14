#!/bin/bash
# 大肥鱼管家（Dafeiyu）一行安装 / 更新：
#   curl -fsSL https://anrans.github.io/dafeiyu-butler/install.sh | bash
#
# 做的事情：从 GitHub Releases 下载最新的 Dafeiyu.zip → 校验 SHA-256 → 安装到 /Applications
# （没有写权限时装到 ~/Applications）→ 打开。改名前的 Pomelo.app 会移到废纸篓。
# 没有 Apple 开发者签名；用 curl 下载的文件不带“隔离”标记，所以装好可以直接打开，
# 不会出现“无法验证开发者”的拦截。脚本源码：https://github.com/AnranS/dafeiyu-butler/blob/main/docs/install.sh
set -euo pipefail

BASE="https://github.com/AnranS/dafeiyu-butler/releases/latest/download"
DEST="${DAFEIYU_INSTALL_DIR:-${POMELO_INSTALL_DIR:-/Applications}}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "大肥鱼管家只支持 macOS / Dafeiyu only runs on macOS." >&2
  exit 1
fi
major=$(sw_vers -productVersion | cut -d. -f1)
if (( major < 14 )); then
  echo "需要 macOS 14 或更高版本 / Requires macOS 14 or later." >&2
  exit 1
fi
if pgrep -xq Dafeiyu || pgrep -xq Pomelo; then
  echo "大肥鱼管家正在运行：请先点菜单栏面板底部的“退出”（或按 ⌥⌘Q），再重新运行安装命令。" >&2
  echo "Dafeiyu is running: quit it from the menu bar panel (Quit) or with ⌥⌘Q, then run this again." >&2
  exit 1
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "→ 下载 / Downloading…"
# 新版本的安装包叫 Dafeiyu.zip；最新发布还是改名前的版本时退回 Pomelo.zip
ZIP=Dafeiyu.zip
if ! curl -fL --progress-bar "$BASE/$ZIP" -o "$TMP/$ZIP"; then
  ZIP=Pomelo.zip
  curl -fL --progress-bar "$BASE/$ZIP" -o "$TMP/$ZIP"
fi
curl -fsSL "$BASE/SHA256SUMS.txt" -o "$TMP/SHA256SUMS.txt"

echo "→ 校验 / Verifying checksum…"
(cd "$TMP" && grep " $ZIP\$" SHA256SUMS.txt | shasum -a 256 -c -)

ditto -x -k "$TMP/$ZIP" "$TMP/unpacked"
APP_NAME=""
for name in Dafeiyu.app Pomelo.app; do
  if [[ -d "$TMP/unpacked/$name" ]]; then APP_NAME="$name"; break; fi
done
if [[ -z "$APP_NAME" ]]; then
  echo "安装包内容异常 / Unexpected archive contents." >&2
  exit 1
fi

if [[ ! -w "$DEST" ]]; then
  DEST="$HOME/Applications"
  mkdir -p "$DEST"
fi

echo "→ 安装到 / Installing to $DEST"
rm -rf "${DEST:?}/$APP_NAME"
ditto "$TMP/unpacked/$APP_NAME" "$DEST/$APP_NAME"
xattr -dr com.apple.quarantine "$DEST/$APP_NAME" 2>/dev/null || true
# 改名前的旧版移到废纸篓（可以从废纸篓里放回）
if [[ "$APP_NAME" == "Dafeiyu.app" && -d "$DEST/Pomelo.app" ]]; then
  mv "$DEST/Pomelo.app" "$HOME/.Trash/Pomelo-$(date +%Y%m%d-%H%M%S).app" 2>/dev/null \
    && echo "   改名前的 Pomelo.app 已移到废纸篓 / The old Pomelo.app was moved to the Trash."
fi

echo "✅ 已安装 / Installed: $DEST/$APP_NAME"
echo "   首次运行请在 系统设置 › 隐私与安全性 › 完全磁盘访问权限 中添加大肥鱼管家。"
echo "   On first run, add Dafeiyu under System Settings › Privacy & Security › Full Disk Access."
if [[ -z "${DAFEIYU_NO_OPEN:-${POMELO_NO_OPEN:-}}" ]]; then
  open "$DEST/$APP_NAME"
fi
