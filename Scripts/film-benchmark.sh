#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/film-benchmark
if [[ "${1:-}" != "--built" ]]; then
    files=()
    for f in Studio/*.swift; do
        if [[ "$f" != */App.swift ]]; then files+=("$f"); fi
    done
    xcrun swiftc -target "$(uname -m)-apple-macosx15.0" -swift-version 5 -O -whole-module-optimization -num-threads 5 \
        -module-cache-path "$PWD/.build/CLI-Modules" -import-objc-header ArchiveBridge.h -larchive \
        -o .build/film-checks "${files[@]}" Tests/*.swift
fi
.build/film-checks "$PWD/.build/film-benchmark" --film-benchmark
