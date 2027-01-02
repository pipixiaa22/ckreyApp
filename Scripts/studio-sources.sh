#!/bin/bash
# Sourced from the repository root by tools with their own @main entry point.
studio_sources=()
while IFS= read -r -d '' source_file; do
    studio_sources+=("$source_file")
done < <(find Studio -type f -name '*.swift' ! -path 'Studio/App/App.swift' -print0 | LC_ALL=C sort -z)
