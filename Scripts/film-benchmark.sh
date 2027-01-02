#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/film-benchmark
if [[ "${1:-}" != "--built" ]]; then
    source Scripts/studio-sources.sh
    xcrun swiftc -target "$(uname -m)-apple-macosx15.0" -swift-version 5 -O -whole-module-optimization -num-threads 5 \
        -module-cache-path "$PWD/.build/CLI-Modules" -import-objc-header ArchiveBridge.h -larchive -lz "$webp_archive" \
        -o .build/film-checks "${studio_sources[@]}" Tests/*.swift
fi
.build/film-checks "$PWD/.build/film-benchmark" --film-benchmark
