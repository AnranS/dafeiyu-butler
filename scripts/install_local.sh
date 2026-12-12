#!/bin/bash
# 本机安装：构建 → 彻底退出正在运行的 Pomelo → 替换“应用程序”里的 Pomelo.app → 重新打开
#   ./scripts/install_local.sh
# 钥匙串里有 Apple Development 证书时自动用它签名：签名固定，以后重新构建不用再授权“辅助功能”和“完全磁盘访问权限”
# （第一次从临时签名换成证书签名时需要重新授权一次）。
#   SIGN_IDENTITY="Apple Development: xxx" ./scripts/install_local.sh   # 指定证书
#   SIGN_IDENTITY=- ./scripts/install_local.sh                           # 强制临时签名（ad-hoc）
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
  SIGN_IDENTITY=${SIGN_IDENTITY:--}
fi
export SIGN_IDENTITY
./scripts/build_app.sh

DEST="/Applications/Pomelo.app"
EXE="$DEST/Contents/MacOS/Pomelo"
BACKUP="${TMPDIR:-/tmp}/Pomelo-previous-$(date +%Y%m%d-%H%M%S).app"

# 彻底退出：开着菜单栏时 ⌘Q / “退出”只会隐藏主窗口，这里直接结束进程
if pgrep -f "^$EXE" >/dev/null; then
  pkill -TERM -f "^$EXE" || true
  for _ in $(seq 50); do
    pgrep -f "^$EXE" >/dev/null || break
    sleep 0.1
  done
fi

rm -rf "$DEST.new"
ditto build/Pomelo.app "$DEST.new"
if [[ -d "$DEST" ]]; then mv "$DEST" "$BACKUP"; fi
mv "$DEST.new" "$DEST"

if [[ "$SIGN_IDENTITY" == "-" ]]; then SIGNED="临时签名（每次构建都要重新授权）"; else SIGNED="开发证书签名"; fi
# 变量后面紧跟中文标点时必须加花括号，否则 bash 会把标点的字节当成变量名的一部分
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "${DEST}/Contents/Info.plist")
echo "✅ 已安装 Pomelo ${VERSION} 到 ${DEST}（${SIGNED}）"
if [[ -d "${BACKUP}" ]]; then echo "   旧版本备份在 ${BACKUP}"; fi
open "$DEST"
