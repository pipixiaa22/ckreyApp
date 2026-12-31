#!/bin/bash
# Release-optimized, isolated full-window test with the Debug instrumentation.
set -euo pipefail
cd "$(dirname "$0")/.."
build="$PWD/.build/grid"
if [[ "$#" == 0 ]]; then
  xcodebuild -project MangaStudio.xcodeproj -scheme MangaStudio -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$build" \
    ONLY_ACTIVE_ARCH=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG -quiet build
elif [[ "$#" != 1 || "$1" != "--built" ]]; then
  echo "Usage: $0 [--built]" >&2
  exit 2
fi
root=$(mktemp -d "$PWD/.build/library.XXXXXXXX")
echo "$root"
MANGA_STUDIO_TEST_ROOT="$root" MANGA_STUDIO_UI_CHECK=1 MANGA_LIBRARY_BENCH=1 \
  MANGA_STUDIO_NAV_CHECK=1 MANGA_STUDIO_INPUT_CHECK=1 \
  "$build/Build/Products/Release/漫格.app/Contents/MacOS/漫格" \
  -library-sidebar-visible YES -library-sidebar-width 210
test "$(cat "$root/result.txt")" = ok || { cat "$root/result.txt"; exit 1; }
