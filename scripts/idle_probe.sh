#!/bin/bash
# 量“常驻后台时空转”的 CPU：把调试版装进独立的测试包（bundle id app.dafeiyu.l10ntest，不碰正式 App 的设置），
# 像用户一样点开再关上菜单栏面板，每一段打印本进程占了多少 CPU（占一个核的百分比），然后清理测试包。
# 跑的时候菜单栏上会多出一个图标、面板会弹出来几秒（约 1 分钟结束）。
#   用法：scripts/idle_probe.sh            只量后台和菜单栏面板
#         scripts/idle_probe.sh --window   再把主窗口摆出来量两页（窗口会出现半分钟左右，不抢键盘焦点）
#         scripts/idle_probe.sh --window --sample "monitor page" /tmp/out.txt
#                                          某一段（名字里含这几个字）开始时抓 4 秒调用栈写到文件里，看 CPU 花在哪
#         scripts/idle_probe.sh --force-visible
#                                          显示器休眠 / 锁屏时用：窗口只要没隐藏就按“看得见”来量（没有屏幕刷新限速，是上限）
set -euo pipefail
cd "$(dirname "$0")/.."
EXTRA=()
SAMPLE_PHASE=""
SAMPLE_OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --window) EXTRA+=(-PomeloIdleProbeWindow) ;;
    --force-visible) EXTRA+=(-PomeloIdleProbeForceVisible) ;;
    --sample) SAMPLE_PHASE="$2"; SAMPLE_OUT="$3"; shift 2 ;;
  esac
  shift
done
TEST_ID=app.dafeiyu.l10ntest

swift build --product DafeiyuApp 2>&1 | tail -1
BIN=$(swift build --product DafeiyuApp --show-bin-path)
WORK=$(mktemp -d /tmp/dfy-probe.XXXXXX)
APP="$WORK/DafeiyuPreview.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
  defaults delete "$TEST_ID" >/dev/null 2>&1 || true
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN/DafeiyuApp" "$APP/Contents/MacOS/Dafeiyu"
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $TEST_ID" "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp -R Resources/Localization/*.lproj "$APP/Contents/Resources/"
cp Resources/Fonts/*.woff2 "$APP/Contents/Resources/Fonts/"
cp Resources/Widgets/*.png "$APP/Contents/Resources/"
codesign --force --sign - --timestamp=none "$APP" >/dev/null 2>&1

"$APP/Contents/MacOS/Dafeiyu" -PomeloBackgroundTest -PomeloIdleProbe ${EXTRA[@]+"${EXTRA[@]}"} 2>/dev/null | while IFS= read -r line; do
  case "$line" in
    PROBE-BEGIN*)
      if [ -n "$SAMPLE_PHASE" ] && [[ "$line" == *"$SAMPLE_PHASE"* ]]; then
        PID=$(pgrep -f "^$APP/Contents/MacOS/Dafeiyu" | head -1)
        # 调用栈之外再记一份内存分布（.vmmap），看内存花在哪
        [ -n "$PID" ] && (sample "$PID" 4 -file "$SAMPLE_OUT" >/dev/null 2>&1; vmmap --summary "$PID" > "$SAMPLE_OUT.vmmap" 2>/dev/null &)
      fi ;;
    PROBE*) echo "$line" ;;
  esac
done
