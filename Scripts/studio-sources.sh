#!/bin/bash
# Sourced from the repository root by tools with their own @main entry point.
studio_sources=()
while IFS= read -r -d '' source_file; do
    studio_sources+=("$source_file")
done < <(find Studio -type f -name '*.swift' ! -path 'Studio/App/App.swift' -print0 | LC_ALL=C sort -z)

# Build the same bundled C sources used by the synchronized Xcode targets.
webp_archive="$PWD/.build/webp-$(uname -m).a"
if [[ ! -f "$webp_archive" ]] || [[ -n "$(find Vendor/libwebp Studio/Library/ColdPixels.c ArchiveBridge.h Scripts/studio-sources.sh -type f -newer "$webp_archive" -print -quit)" ]]; then
    (
        src="$PWD"
        work=$(mktemp -d "$src/.build/webp.XXXXXXXX")
        trap 'rm -rf "$work"' EXIT
        cd "$work"
        printf '%s\0' "$src"/Vendor/libwebp/src/{dec,dsp,enc,utils}/*.c "$src"/Vendor/libwebp/sharpyuv/*.c "$src"/Studio/Library/ColdPixels.c |
            xargs -0 -n 8 -P 4 xcrun clang -O2 -mmacosx-version-min=15.0 -I "$src/Vendor/libwebp" -c
        xcrun libtool -static -no_warning_for_no_symbols -o codec.a ./*.o
        mv codec.a "$webp_archive"
    )
fi
