#!/bin/bash
# 离线测试：只在临时目录中安装虚拟包。下载、构建、进程、签名和 GUI 均用替身。
set -euo pipefail
cd "$(dirname "$0")/.."
export TEST_ROOT
TEST_ROOT=$(mktemp -d /private/tmp/dafeiyu-test.XXXXXXXX)
trap 'rm -rf "$TEST_ROOT"' EXIT
export TMPDIR="$TEST_ROOT/tmp" HOME="$TEST_ROOT/home" SIGN_IDENTITY=-
export DAFEIYU_INSTALL_DIR="$TEST_ROOT/Applications [test]+"
dest="$DAFEIYU_INSTALL_DIR"
app="$dest/Dafeiyu.app"
old="$dest/Pomelo.app"
mkdir -p "$TEST_ROOT"/{tmp,home,bin,scripts,docs,build,release} "$dest"
cp docs/install.sh "$TEST_ROOT/docs/"
cp scripts/install_local.sh "$TEST_ROOT/scripts/"
cp Resources/Info.plist "$TEST_ROOT/Info.plist"
cd "$TEST_ROOT"
trap 'echo "Installer test failed at line $LINENO. ${output:-}" >&2' ERR

cat > bin/stub <<'STUB'
#!/bin/bash
set -eu
case "${0##*/}" in
  curl) out=${!#}; cp "$TEST_ROOT/release/${out##*/}" "$out" ;;
  build_app.sh) cp -R release/Dafeiyu.app build/ ;;
  codesign) [[ ! -f "$TEST_ROOT/bad-signature" ]] ;;
  pgrep) grep -Eq "$2" "$TEST_ROOT/running" ;;
  pkill) echo "$3" >> "$TEST_ROOT/killed"; : > "$TEST_ROOT/running" ;;
  mv)
    if [[ -f "$TEST_ROOT/fail" && "$1" == */.dafeiyu-install.*/Dafeiyu.app ]]; then exit 73; fi
    exec /bin/mv "$@" ;;
  open|pluginkit) exit 0 ;;
esac
STUB
chmod +x bin/stub
for name in curl codesign pgrep pkill mv open pluginkit; do ln -s stub "bin/$name"; done
ln -s ../bin/stub scripts/build_app.sh
export PATH="$TEST_ROOT/bin:/usr/bin:/bin"

bundle() {
  local dir="$1/Contents" name=${1##*/}
  mkdir -p "$dir/MacOS"
  cp Info.plist "$dir/Info.plist"
  plutil -replace CFBundleIdentifier -string "$2" "$dir/Info.plist"
  touch "$dir/MacOS/${name%.app}"
  chmod +x "$dir/MacOS/${name%.app}"
}
expect_failure() {
  if output=$("$@" 2>&1); then echo "Expected failure: $*"; echo "$output"; exit 1; fi
}
bundle release/Dafeiyu.app app.pomelo.cleaner
touch release/Dafeiyu.app/new
(cd release && ditto -c -k --keepParent Dafeiyu.app Dafeiyu.zip && shasum -a 256 Dafeiyu.zip > SHA256SUMS.txt)
bundle "$old" other.pomelo
bundle "$app" app.pomelo.cleaner.store
touch "$app/old" "$app.new"
echo "$app/Contents/MacOS/Dafeiyu -flag" > running
for script in docs/install.sh scripts/install_local.sh; do
  expect_failure /bin/bash "$script"
  [[ "$output" == *'Refusing to replace'* ]]
  [[ -f "$app/old" && ! -e killed ]]
done
mv "$app" foreign.app
plutil -replace CFBundleIdentifier -string app.pomelo.cleaner foreign.app/Contents/Info.plist
ln -s "$TEST_ROOT/foreign.app" "$app"
expect_failure /bin/bash scripts/install_local.sh
[[ -L "$app" && ! -e killed ]]
unlink "$app"
touch "$app"
expect_failure /bin/bash docs/install.sh
[[ -f "$app" && ! -e killed ]]
unlink "$app"

bundle "$app" app.pomelo.cleaner
plutil -replace CFBundleIdentifier -string app.pomelo.cleaner.store release/Dafeiyu.app/Contents/Info.plist
expect_failure /bin/bash scripts/install_local.sh
[[ "$output" == *'Unexpected app bundle'* && ! -e killed ]]
plutil -replace CFBundleIdentifier -string app.pomelo.cleaner release/Dafeiyu.app/Contents/Info.plist
touch "$app/old" bad-signature
expect_failure /bin/bash scripts/install_local.sh
[[ -f "$app/old" && ! -e killed ]]
unlink bad-signature
expect_failure /bin/bash docs/install.sh
[[ "$output" == *'Dafeiyu is running'* ]]
[[ -f "$app/old" && ! -e killed ]]

touch fail
expect_failure /bin/bash scripts/install_local.sh
[[ -f "$app/old" && -s killed && -f "$app.new" && -d "$old" ]]
unlink fail
echo "$old/Contents/MacOS/Pomelo" > running
/bin/bash scripts/install_local.sh
[[ -f "$app/new" && -d "$old" && -s running && -f "$app.new" ]]
test "$(find tmp -name old | wc -l)" -eq 1
test "$(find tmp -name 'Dafeiyu-previous.*' | wc -l)" -eq 1

: > running
plutil -replace CFBundleIdentifier -string app.pomelo.cleaner "$old/Contents/Info.plist"
/bin/bash < docs/install.sh
[[ -f "$app/new" && ! -e "$old" ]]
test "$(find tmp -name Pomelo.app | wc -l)" -eq 1
test "$(find "$dest" -name '.dafeiyu-install.*' | wc -l)" -eq 0
DAFEIYU_INSTALL_DIR="$TEST_ROOT/clean" /bin/bash docs/install.sh
[[ -f "$TEST_ROOT/clean/Dafeiyu.app/new" ]]
test "$(find tmp -name 'Dafeiyu-previous.*' | wc -l)" -eq 2
echo 'Offline installer tests passed.'
