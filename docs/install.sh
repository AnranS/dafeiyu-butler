#!/bin/bash
# 大肥鱼管家（Dafeiyu）一行安装 / 更新：
#   curl -fsSL https://anrans.github.io/dafeiyu-butler/install.sh | bash
#
# 做的事情：从 GitHub Releases 下载最新的 Dafeiyu.zip → 校验 SHA-256 → 安装到 /Applications
# （没有写权限时装到 ~/Applications）→ 打开。旧版和改名前的 Pomelo.app 会备份到临时目录。
# 签名和公证状态以对应版本的发布说明为准。保留系统的下载隔离标记。
# 脚本源码：https://github.com/AnranS/dafeiyu-butler/blob/main/docs/install.sh
set -euo pipefail

# scripts/install_local.sh 也使用以下函数。商店版和完整版的文件名相同，只能按应用标识判断。
is_full_app() {
  [[ ! -L "$1" && ! -L "$1/Contents" && ! -L "$1/Contents/Info.plist" &&
     -f "$1/Contents/Info.plist" &&
     "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" == app.pomelo.cleaner ]]
}

check_install_target() {
  if [[ -e "$1" || -L "$1" ]] && ! is_full_app "$1"; then
    echo "保留同名的商店版或未知项目 / Refusing to replace the Store edition or an unknown item: $1" >&2
    echo "请用 DAFEIYU_INSTALL_DIR 指定其他目录 / Set DAFEIYU_INSTALL_DIR to another folder." >&2
    return 1
  fi
}

# 限定到目标路径和完整的可执行文件名，不匹配其他目录中的同名应用或辅助进程。
app_pattern() {
  local name=${1##*/}
  printf '^%s([[:space:]]|$)' "$(printf '%s' "$1/Contents/MacOS/${name%.app}" | sed 's/[][\\.^$*+?(){}|]/\\&/g')"
}

app_running() {
  local status=0
  pgrep -f "$1" >/dev/null || status=$?
  if (( status > 1 )); then
    echo "无法检查应用是否已退出 / Unable to check running applications." >&2
    exit "$status"
  fi
  (( status == 0 ))
}

require_stopped() {
  if app_running "$1"; then
    echo "大肥鱼管家正在运行：请先点菜单栏面板底部的“退出”（或按 ⌥⌘Q），再重新运行安装命令。" >&2
    echo "Dafeiyu is running: quit it from the menu bar panel (Quit) or with ⌥⌘Q, then run this again." >&2
    return 1
  fi
}

install_bundle() (
  local source=$1 prepare=$3 name=${1##*/} dir target legacy stage backup=""
  dir=$(cd "$2" && pwd -P)
  target="$dir/$name"
  legacy="$dir/Pomelo.app"
  check_install_target "$target"

  # 与目标同卷暂存，签名及内容检查通过后才退出旧版。替换失败时还原原路径。
  stage=$(mktemp -d "$dir/.dafeiyu-install.XXXXXXXX")
  cleanup_install() {
    if [[ -d "$stage/previous.app" && ! -e "$target" && ! -L "$target" ]]; then
      mv "$stage/previous.app" "$target" || true
    fi
    rm -rf "$stage/$name"
    rmdir "$stage" 2>/dev/null || echo "保留备份 / Backup retained: $stage" >&2
    if [[ -n "$backup" ]]; then
      rmdir "$backup" 2>/dev/null || echo "旧版备份 / Backup: $backup"
    fi
  }
  trap cleanup_install EXIT
  mv "$source" "$stage/$name"
  if ! is_full_app "$stage/$name" || [[ ! -x "$stage/$name/Contents/MacOS/${name%.app}" ]]; then
    echo "安装包内容异常 / Unexpected app bundle." >&2
    exit 1
  fi
  codesign --verify --deep --strict "$stage/$name"

  check_install_target "$target"
  if [[ "$name" != Dafeiyu.app ]] || ! is_full_app "$legacy"; then legacy=""; fi
  backup=$(mktemp -d "${TMPDIR:-/tmp}/Dafeiyu-previous.XXXXXXXX")
  if [[ -d "$target" ]]; then "$prepare" "$(app_pattern "$target")"; fi
  if [[ -n "$legacy" ]] && is_full_app "$legacy"; then "$prepare" "$(app_pattern "$legacy")"; fi
  check_install_target "$target"
  if [[ -d "$target" ]]; then mv "$target" "$stage/previous.app"; fi
  mv "$stage/$name" "$target"
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$backup/$name"; fi
  if [[ -n "$legacy" ]] && is_full_app "$legacy"; then mv "$legacy" "$backup/Pomelo.app"; fi
)

# 直接执行和 curl | bash 才下载。被本地构建脚本引入时只定义安装函数。
if [[ -n "${BASH_SOURCE[0]:-}" && "${BASH_SOURCE[0]:-}" != "$0" ]]; then return 0; fi

BASE="https://github.com/AnranS/dafeiyu-butler/releases/latest/download"
DEST="${DAFEIYU_INSTALL_DIR:-${POMELO_INSTALL_DIR:-}}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "大肥鱼管家只支持 macOS / Dafeiyu only runs on macOS." >&2
  exit 1
fi
major=$(sw_vers -productVersion | cut -d. -f1)
if (( major < 14 )); then
  echo "需要 macOS 14 或更高版本 / Requires macOS 14 or later." >&2
  exit 1
fi
if [[ -z "$DEST" ]]; then
  DEST=/Applications
  if [[ ! -w "$DEST" ]]; then DEST="$HOME/Applications"; fi
fi
mkdir -p "$DEST"
DEST=$(cd "$DEST" && pwd -P)
check_install_target "$DEST/Dafeiyu.app"
for name in Dafeiyu.app Pomelo.app; do
  if is_full_app "$DEST/$name"; then require_stopped "$(app_pattern "$DEST/$name")"; fi
done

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

echo "→ 安装到 / Installing to $DEST"
install_bundle "$TMP/unpacked/$APP_NAME" "$DEST" require_stopped

echo "✅ 已安装 / Installed: $DEST/$APP_NAME"
echo "   首次运行请在 系统设置 › 隐私与安全性 › 完全磁盘访问权限 中添加大肥鱼管家。"
echo "   On first run, add Dafeiyu under System Settings › Privacy & Security › Full Disk Access."
if [[ -z "${DAFEIYU_NO_OPEN:-${POMELO_NO_OPEN:-}}" ]]; then
  open "$DEST/$APP_NAME"
fi
