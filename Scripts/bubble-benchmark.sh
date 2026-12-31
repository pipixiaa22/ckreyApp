#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
dir="$PWD/.build/bubble-benchmark"
mkdir -p "$dir"
built=0
for option in "$@"; do
    case "$option" in
        --built) built=1 ;;
        --viewport) export MANGA_VIEWPORT_BENCH=1 ;;
        --color) export MANGA_COLOR_BENCH=1 ;;
        --layers) export MANGA_LAYER_BENCH=1 ;;
        --reduced) export MANGA_STUDIO_TEST_REDUCED=1 ;;
        *) echo "Usage: $0 [--built] [--viewport|--layers|--color] [--reduced]" >&2; exit 2 ;;
    esac
done
if [[ $built == 0 ]]; then
    xcodebuild -project MangaStudio.xcodeproj -scheme MangaStudio -configuration Release \
        -destination 'platform=macOS,arch=arm64' -derivedDataPath "$dir/build" \
        ONLY_ACTIVE_ARCH=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG -quiet build
fi
app="${MANGA_BUBBLE_APP:-$dir/build/Build/Products/Release/漫格.app}"
root=$(mktemp -d "$dir/run.XXXXXXXX")
echo "$root"
cp "Examples/望潮岬 · 十二页漫画.sbe" "$root/sample.sbe"
MANGA_STUDIO_TEST_ROOT="$root" MANGA_STUDIO_UI_CHECK=1 MANGA_BUBBLE_BENCH=1 \
    "$app/Contents/MacOS/漫格" -library-sidebar-visible YES -library-sidebar-width 210
test "$(cat "$root/result.txt")" = ok || { cat "$root/result.txt"; exit 1; }
