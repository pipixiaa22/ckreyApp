#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
tmp=$(mktemp -d "$PWD/.build/check.XXXXXXXX")
echo "$tmp"
# Normal native checks need only this checkout. Qt interoperability is opt-in.
if [[ -n "${SBE_LEGACY_ROOT:-}" ]]; then
  legacy_python="$SBE_LEGACY_ROOT/.venv/bin/python"
  if [[ ! -x "$legacy_python" || ! -f "$SBE_LEGACY_ROOT/project_store.py" ]]; then
    echo "SBE_LEGACY_ROOT must point to a Qt checkout with its .venv" >&2
    exit 1
  fi
  "$legacy_python" Tests/legacy.py make "$tmp"
fi
if command -v ffmpeg >/dev/null 2>&1; then
  ffmpeg -v error -f lavfi -i testsrc2=size=320x180:rate=24:duration=2 -f lavfi -i sine=frequency=440:duration=2 -c:v libx264 -pix_fmt yuv420p -c:a aac "$tmp/test.mp4"
  for ext in avi mkv mov m4v flv ts mts; do
    ffmpeg -v error -i "$tmp/test.mp4" -an -c:v copy "$tmp/test.$ext"
  done
  ffmpeg -v error -i "$tmp/test.mp4" -an -c:v wmv2 "$tmp/test.wmv"
  if ffmpeg -hide_banner -encoders 2>/dev/null | grep -q 'libvpx '; then
    ffmpeg -v error -i "$tmp/test.mp4" -an -c:v libvpx -deadline realtime "$tmp/test.webm"
  fi
fi
files=()
for f in Studio/*.swift; do
  if [[ "$f" != */App.swift ]]; then files+=("$f"); fi
done
xcrun swiftc -target "$(uname -m)-apple-macosx15.0" -swift-version 5 -module-cache-path "$PWD/.build/CLI-Modules" -import-objc-header ArchiveBridge.h -larchive -o .build/checks "$@" "${files[@]}" Tests/*.swift
.build/checks "$tmp"
if [[ -n "${legacy_python:-}" && "$*" = *"-O"* ]]; then
  "$legacy_python" Tests/benchmark_qt.py "$tmp"
  .build/checks "$tmp" --benchmark
fi
if [[ -n "${legacy_python:-}" ]]; then
  "$legacy_python" Tests/legacy.py verify "$tmp"
  "$legacy_python" Tests/verify_video.py "$tmp"
fi
