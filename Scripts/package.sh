#!/bin/bash
# Build a locally signed macOS distribution. No network or Python required.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -eq 0 ]]; then
  Scripts/build.sh Release
elif [[ $# -ne 1 || "$1" != "--built" ]]; then
  echo "用法：Scripts/package.sh [--built]。只支持单版本打包。" >&2
  exit 2
fi
source_app="$PWD/.build/Build/Products/Release/漫格.app"
codesign --verify --strict --deep "$source_app"
# Serialize replacement even when two builds finish together.
exec 9>>"$PWD/.build/package.lock"
lockf 9
dest="$PWD/dist"
app="$dest/漫格.app"
image="$dest/漫格.dmg"
if [[ -L "$dest" || -L "$app" || -L "$image" || ( -e "$image" && ! -f "$image" ) ]]; then
  echo "分发路径异常，已停止打包。" >&2
  exit 1
fi
is_studio_bundle() {
  [[ ! -L "$1" && "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" == "local.mangastudio.editor" ]]
}
if [[ -e "$app" ]] && ! is_studio_bundle "$app"; then
  echo "目标位置已有其他文件，无法替换：$app" >&2
  exit 1
fi
mkdir -p "$dest"
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
installing=false
cleanup() {
  # A failed install must leave the last working pair in place.
  if [[ "$installing" == true && -e "$stage/漫格.dmg" ]]; then
    if [[ ! -e "$stage/漫格/漫格.app" ]]; then mv "$app" "$stage/漫格/漫格.app"; fi
    if [[ -e "$stage/old.app" ]]; then mv "$stage/old.app" "$app"; fi
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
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
codesign --verify --strict --deep "$stage/漫格/漫格.app"

# Keep the old bundle only for rollback until the verified DMG is in place.
installing=true
if [[ -e "$app" ]]; then mv "$app" "$stage/old.app"; fi
mv "$stage/漫格/漫格.app" "$app"
mv -f "$stage/漫格.dmg" "$image"

# Migrate old version/feature directories without following links or
# recursively deleting directories that may also hold unrelated files.
for legacy in "$dest"/漫格-*; do
  [[ -d "$legacy" && ! -L "$legacy" ]] || continue
  old="$legacy/漫格.app"
  [[ -e "$old" || -f "$legacy/漫格.dmg" ]] || continue
  if [[ -e "$old" || -L "$old" ]]; then
    is_studio_bundle "$old" || continue
    rm -rf "$old"
  fi
  if [[ -f "$legacy/漫格.dmg" && ! -L "$legacy/漫格.dmg" ]]; then rm -f "$legacy/漫格.dmg"; fi
  rmdir "$legacy" 2>/dev/null || true
done
du -sh "$app" "$image"
