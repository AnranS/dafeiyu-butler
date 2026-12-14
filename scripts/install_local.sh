#!/bin/bash
# 本机安装：构建 → 彻底退出正在运行的大肥鱼管家 → 替换“应用程序”里的 Dafeiyu.app → 重新打开
# 构建出来的包是直接移过去的，build/ 里不留第二份（不然 Spotlight、启动台里会有两个大肥鱼管家）
#   ./scripts/install_local.sh
# 钥匙串里有 Apple Development 证书时自动用它签名：签名固定，以后重新构建不用再授权“辅助功能”和“完全磁盘访问权限”
# （第一次从临时签名换成证书签名时需要重新授权一次）。
#   SIGN_IDENTITY="Apple Development: xxx" ./scripts/install_local.sh   # 指定证书
#   SIGN_IDENTITY=- ./scripts/install_local.sh                           # 强制临时签名（ad-hoc）
# 改名前的 Pomelo.app（同一个 bundle id）会一起退出，并移到临时目录备份，避免“应用程序”里有两个。
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
  SIGN_IDENTITY=${SIGN_IDENTITY:--}
fi
export SIGN_IDENTITY
./scripts/build_app.sh

DEST="/Applications/Dafeiyu.app"
OLD="/Applications/Pomelo.app"
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP="${TMPDIR:-/tmp}/Dafeiyu-previous-${STAMP}.app"
OLD_BACKUP="${TMPDIR:-/tmp}/Pomelo-previous-${STAMP}.app"

# 彻底退出：开着菜单栏时 ⌘Q / “退出”只会隐藏主窗口，这里直接结束进程
quit_app() {
  local exe="$1"
  if pgrep -f "^$exe" >/dev/null; then
    pkill -TERM -f "^$exe" || true
    for _ in $(seq 50); do
      pgrep -f "^$exe" >/dev/null || break
      sleep 0.1
    done
  fi
}
quit_app "$DEST/Contents/MacOS/Dafeiyu"
quit_app "$OLD/Contents/MacOS/Pomelo"

rm -rf "$DEST.new"
mv build/Dafeiyu.app "$DEST.new"
if [[ -d "$DEST" ]]; then mv "$DEST" "$BACKUP"; fi
mv "$DEST.new" "$DEST"
if [[ -d "$OLD" ]]; then mv "$OLD" "$OLD_BACKUP"; fi

if [[ "$SIGN_IDENTITY" == "-" ]]; then SIGNED="临时签名（每次构建都要重新授权）"; else SIGNED="开发证书签名"; fi
# 变量后面紧跟中文标点时必须加花括号，否则 bash 会把标点的字节当成变量名的一部分
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "${DEST}/Contents/Info.plist")
echo "✅ 已安装大肥鱼管家 ${VERSION} 到 ${DEST}（${SIGNED}）"
if [[ -d "${BACKUP}" ]]; then echo "   旧版本备份在 ${BACKUP}"; fi
if [[ -d "${OLD_BACKUP}" ]]; then echo "   改名前的 Pomelo.app 移到了 ${OLD_BACKUP}"; fi
# 登记桌面小组件（App 打开时系统也会登记，这里提前做，小组件库里马上能看到）
pluginkit -a "$DEST/Contents/PlugIns/DafeiyuWidgets.appex" 2>/dev/null || true
open "$DEST"
