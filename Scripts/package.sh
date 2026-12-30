#!/bin/bash
# Build a locally signed macOS distribution. No network or Python required.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "${1:-}" != "--built" ]]; then Scripts/build.sh Release; fi
source_app="$PWD/.build/Build/Products/Release/漫格.app"
codesign --verify --strict --deep "$source_app"
distribution="$PWD/dist"
dest="$distribution"
if [[ "${2:-}" == "--side-by-side" ]]; then
  version=$(plutil -extract CFBundleShortVersionString raw "$source_app/Contents/Info.plist")
  dest="$distribution/漫格-$version"
fi
mkdir -p "$dest"
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
mkdir -p "$stage/漫格/示例工程"
ditto "$source_app" "$stage/漫格/漫格.app"
ln -s /Applications "$stage/漫格/Applications"
ditto Examples/Single "$stage/漫格/示例工程"
ditto "Examples/三页漫画示例.sbe" "$stage/漫格/示例工程/三页漫画示例.sbe"
ditto "Examples/望潮岬 · 十二页漫画.sbe" "$stage/漫格/示例工程/望潮岬 · 十二页漫画.sbe"
ditto "Examples/望潮岬 · 视频工作台.sbe" "$stage/漫格/示例工程/望潮岬 · 视频工作台.sbe"
ditto LICENSE "$stage/漫格/LICENSE"
ditto README.md "$stage/漫格/使用说明.md"
hdiutil create -quiet -volname "漫格" -fs HFS+ -format UDZO -srcfolder "$stage/漫格" "$stage/漫格.dmg"
hdiutil verify -quiet "$stage/漫格.dmg"
# Retain any existing local build instead of merging old and new signed bundles.
if [[ -e "$dest/漫格.app" ]]; then mv "$dest/漫格.app" "$stage/previous.app"; fi
if [[ -e "$dest/漫格.dmg" ]]; then mv "$dest/漫格.dmg" "$stage/previous.dmg"; fi
mv "$stage/漫格/漫格.app" "$dest/漫格.app"
mv "$stage/漫格.dmg" "$dest/漫格.dmg"
codesign --verify --strict --deep "$dest/漫格.app"
du -sh "$dest/漫格.app" "$dest/漫格.dmg"
