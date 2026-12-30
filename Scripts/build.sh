#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-Release}"
mkdir -p .build
xcodebuild -project MangaStudio.xcodeproj -scheme MangaStudio -configuration "$config" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$PWD/.build" -quiet build
echo "$PWD/.build/Build/Products/$config/漫格.app"
