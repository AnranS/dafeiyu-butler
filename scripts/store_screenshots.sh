#!/bin/bash
# Build an offline, non-shipping snapshot harness and remove only its temporary sample tree.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d /private/tmp/dafeiyu-store-shots.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
sources=()
while read -r file; do sources+=("$file"); done < <(sed -n 's,^ *- \.\./\(Sources/.*\.swift\)$,\1,p' Store/project.yml)
swiftc -swift-version 5 -parse-as-library -D APP_STORE -D STORE_PREVIEW \
  Store/Sources/*.swift Store/Preview/Screenshots.swift "${sources[@]}" -o "$work/Snapshots"
for language in zh-Hans en; do
  DAFEIYU_LANG="$language" "$work/Snapshots" "$work" "$PWD/build/store/screenshots/$language" -AppleLanguages "($language)"
done
