#!/bin/bash
# 量“常驻后台时空转”的 CPU：把调试版装进独立的测试包（bundle id app.dafeiyu.l10ntest，不碰正式 App 的设置），
# 像用户一样点开再关上菜单栏面板，每一段打印本进程占了多少 CPU（占一个核的百分比），然后清理测试包。
# 跑的时候菜单栏上会多出一个图标、面板会弹出来几秒（约 1 分钟结束）。
#   用法：scripts/idle_probe.sh            只量后台和菜单栏面板
#         scripts/idle_probe.sh --window   再把主窗口摆出来量两页（窗口会出现半分钟左右，不抢键盘焦点）
#         scripts/idle_probe.sh --window --sample "monitor page" /tmp/out.txt
#                                          某一段（名字里含这几个字，取第一段）开始时抓 4 秒调用栈写到文件里，看 CPU 花在哪；
#                                          同时写 <文件>.vmmap（内存分布）和 <文件>.heap（堆里各类对象）
#         scripts/idle_probe.sh --window --mem-snap 300 /tmp/peak.vmmap
#                                          内存占用第一次超过 300 MB 的那一刻抓一份内存分布（和 2 秒调用栈 .sample），查峰值是谁撑起来的
#         scripts/idle_probe.sh --window --env MallocStackLogging=1 --exec "after main window" 'malloc_history $PID -callTree > /tmp/live.txt'
#                                          --env 给被测的 App 加环境变量；--exec 在某一段开始时跑一条命令（$PID 是被测进程）
#         scripts/idle_probe.sh --force-visible
#                                          显示器休眠 / 锁屏时用：窗口只要没隐藏就按“看得见”来量（没有屏幕刷新限速，是上限）
set -euo pipefail
cd "$(dirname "$0")/.."
EXTRA=()
SAMPLE_PHASE=""
SAMPLE_OUT=""
MEM_SNAP_MB=""
MEM_SNAP_OUT=""
EXEC_PHASE=""
EXEC_CMD=""
RUN_ENV=()
while [ $# -gt 0 ]; do
  case "$1" in
    --window) EXTRA+=(-PomeloIdleProbeWindow) ;;
    --force-visible) EXTRA+=(-PomeloIdleProbeForceVisible) ;;
    --page-switch) EXTRA+=(-PomeloIdleProbePageSwitch) ;;
    --tick-layers) EXTRA+=(-PomeloIdleProbeTickLayers "$2"); shift ;;
    --sample) SAMPLE_PHASE="$2"; SAMPLE_OUT="$3"; shift 2 ;;
    --mem-snap) MEM_SNAP_MB="$2"; MEM_SNAP_OUT="$3"; shift 2 ;;
    --exec) EXEC_PHASE="$2"; EXEC_CMD="$3"; shift 2 ;;
    --env) RUN_ENV+=("$2"); shift ;;
  esac
  shift
done
# 同时跑别的渲染脚本时用 DFY_TEST_ID 换一个测试包 id，互不清对方的设置
TEST_ID="${DFY_TEST_ID:-app.dafeiyu.l10ntest}"
# 收尾时会把这个 id 的设置整个删掉，所以只认测试包的 id，免得误删正式 App（app.pomelo.cleaner）的设置
[[ "$TEST_ID" =~ ^app\.dafeiyu\.[A-Za-z0-9]*test[A-Za-z0-9]*$ ]] || { echo "DFY_TEST_ID 只能是 app.dafeiyu.<…test…> 这样的测试包 id" >&2; exit 1; }

swift build --product DafeiyuApp 2>&1 | tail -1
BIN=$(swift build --product DafeiyuApp --show-bin-path)
WORK=$(mktemp -d /tmp/dfy-probe.XXXXXX)
APP="$WORK/DafeiyuPreview.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
  defaults delete "$TEST_ID" >/dev/null 2>&1 || true
  rm -f "$HOME/Library/Preferences/$TEST_ID.plist"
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

SAMPLED=0
SNAPPED=0
EXECED=0
env ${RUN_ENV[@]+"${RUN_ENV[@]}"} "$APP/Contents/MacOS/Dafeiyu" -PomeloBackgroundTest -PomeloIdleProbe ${EXTRA[@]+"${EXTRA[@]}"} 2>/dev/null | while IFS= read -r line; do
  case "$line" in
    PROBE-MEM*)
      echo "$line"
      # 内存第一次冲过线的那一刻抓一份内存分布（峰值往往只持续一两秒）
      if [ -n "$MEM_SNAP_MB" ] && [ "$SNAPPED" = 0 ]; then
        MB=$(echo "$line" | sed -E 's/.*footprint ([0-9]+) MB.*/\1/')
        if [ "$MB" -ge "$MEM_SNAP_MB" ] 2>/dev/null; then
          SNAPPED=1
          PID=$(pgrep -f "^$APP/Contents/MacOS/Dafeiyu" | head -1)
          [ -n "$PID" ] && (vmmap --summary "$PID" > "$MEM_SNAP_OUT" 2>/dev/null; sample "$PID" 2 -file "$MEM_SNAP_OUT.sample" >/dev/null 2>&1 &)
        fi
      fi ;;
    PROBE-BEGIN*)
      # 只抓名字对得上的第一段：后面的段名可能也含这几个字（“panel open” 和 “panel opened then closed”），不能把文件盖掉
      if [ -n "$SAMPLE_PHASE" ] && [ "$SAMPLED" = 0 ] && [[ "$line" == *"$SAMPLE_PHASE"* ]]; then
        SAMPLED=1
        PID=$(pgrep -f "^$APP/Contents/MacOS/Dafeiyu" | head -1)
        # 调用栈之外再记内存分布（.vmmap）和堆里各类对象占多少（.heap），看内存花在哪
        [ -n "$PID" ] && (sample "$PID" 4 -file "$SAMPLE_OUT" >/dev/null 2>&1
          vmmap --summary "$PID" > "$SAMPLE_OUT.vmmap" 2>/dev/null
          heap -s "$PID" 2>/dev/null | head -80 > "$SAMPLE_OUT.heap" &)
      fi ;;
    PROBE*) echo "$line" ;;
  esac
  case "$line" in
    PROBE-BEGIN*)
      if [ -n "$EXEC_PHASE" ] && [ "$EXECED" = 0 ] && [[ "$line" == *"$EXEC_PHASE"* ]]; then
        EXECED=1
        PID=$(pgrep -f "^$APP/Contents/MacOS/Dafeiyu" | head -1)
        [ -n "$PID" ] && (PID="$PID" bash -c "$EXEC_CMD" &)
      fi ;;
  esac
done
