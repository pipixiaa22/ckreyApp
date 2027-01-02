#!/bin/bash
# Isolated Release-optimised desktop benchmark. Never points at a user library.
set -euo pipefail
cd "$(dirname "$0")/.."
source_dir="${1:-$PWD}"
label="${2:-current}"
sample="${MANGA_BENCH_SET:-}"
[[ "$label" =~ ^[[:alnum:]_.-]+$ && "$sample" =~ ^[[:alnum:]_.-]*$ ]] || {
  echo 'Use letters, digits, hyphens, dots or underscores in benchmark labels.' >&2
  exit 2
}
dir="$PWD/.build/book-benchmark"
input="$dir/input${sample:+-$sample}"
mkdir -p "$dir"

# A pristine 1.3 checkout has no benchmark entry. Instrument a private copy,
# keeping its original synchronous save and in-memory batch export calls.
if [[ ! -f "$source_dir/Studio/Debug/DebugBookBenchmark.swift" && ! -f "$source_dir/Studio/DebugBookBenchmark.swift" ]]; then
  grep -q '^MARKETING_VERSION = 1.3$' "$source_dir/Studio.xcconfig" || {
    echo 'The comparison source must be 1.3 or include DebugBookBenchmark.swift.' >&2
    exit 2
  }
  work=$(mktemp -d "$dir/compare.XXXXXXXX")
  cp -R "$source_dir"/{Studio,MangaStudio.xcodeproj,Studio.xcconfig,ArchiveBridge.h,Info.plist} "$work/"
  cp -R fonts icons LICENSE DouyinImport "$work/"
  sed -e 's/guard await studio.save()/guard studio.save()/' -e 's/, provider: studio.provider//' \
    Studio/Debug/DebugBookBenchmark.swift > "$work/Studio/DebugBookBenchmark.swift"
  awk '/if let scenario = ProcessInfo.processInfo.environment\["MANGA_BOOK_BENCH"\]/ {p=1}
       p {print} p && /^                    }$/ {exit}' Studio/Debug/DebugTour.swift > "$work/entry"
  grep -q 'try await bookBenchmark' "$work/entry"
  awk -v block="$work/entry" '/if ProcessInfo.processInfo.environment\["MANGA_STUDIO_NAV_CHECK"\]/ {
        while ((getline line < block) > 0) print line
      } {print}' "$source_dir/Studio/DebugTour.swift" > "$work/Studio/DebugTour.swift"
  grep -q 'try await bookBenchmark' "$work/Studio/DebugTour.swift"
  source_dir="$work"
fi

app="$dir/build-$label/Build/Products/Release/漫格.app/Contents/MacOS/漫格"
xcodebuild -project "$source_dir/MangaStudio.xcodeproj" -scheme MangaStudio -configuration Release \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$dir/build-$label" \
  ONLY_ACTIVE_ARCH=YES SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG -quiet build
run_sample() {
  MANGA_BOOK_BENCH="$1" MANGA_STUDIO_TEST_ROOT="$2" MANGA_STUDIO_UI_CHECK=1 "$app" \
    -library-sidebar-visible YES -library-sidebar-width 210
  if [[ "$(cat "$2/result.txt")" != "ok" ]]; then cat "$2/result.txt"; exit 1; fi
}
if [[ ! -f "$input/photo.json" || ! -f "$input/solid.json" ]]; then
  mkdir -p "$input"
  run_sample prepare "$input"
fi
file="$dir/$label${sample:+-$sample}-$(date +%Y%m%d-%H%M%S).csv"
echo "$file"
echo 'build,run,scenario,browse_MiB,first_ms,p95_ms,save_ms,export_s,through_export_MiB,turns_ms' > "$file"
for test in ${MANGA_BENCH_SCENARIOS:-solid3 solid31 photo31 mixed31}; do
  case "$test" in solid3|solid31|photo31|mixed31) ;; *) echo "Unknown scenario $test" >&2; exit 2 ;; esac
  for ((run = 1; run <= ${MANGA_BENCH_RUNS:-3}; run++)); do
    root=$(mktemp -d "$dir/run.XXXXXXXX")
    cp -cR "$input/fixtures" "$root/assets"
    cp "$input/"*.json "$root/"
    run_sample "$test" "$root"
    echo "$label,$run,$(cat "$root/metrics.csv")" | tee -a "$file"
    if [[ -f "$root/lifetime.csv" ]]; then
      cp "$root/lifetime.csv" "${file%.csv}-$test-$run-lifetime.csv"
    fi
    rm -rf "$root"
  done
done
