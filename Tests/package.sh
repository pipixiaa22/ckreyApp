#!/bin/bash
# Run after a Release build. Never touch the real distribution.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$(mktemp -d "$PWD/.build/check-package.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/Scripts" "$root/.build/Build/Products/Release" "$root/bin"
cp Scripts/package.sh "$root/Scripts/"
cp LICENSE README.md "$root/"
ditto Examples "$root/Examples"
ditto .build/Build/Products/Release/漫格.app "$root/.build/Build/Products/Release/漫格.app"
cd "$root"
mkdir -p dist/漫格-1.0 dist/漫格-试用 dist/漫格-资料 outside
ln -s "$root/outside" dist/漫格-链接
touch outside/漫格.dmg dist/漫格-资料/手稿.sbe dist/漫格-试用/手稿.sbe
for dir in dist dist/漫格-1.0 dist/漫格-试用; do
  mkdir -p "$dir/漫格.app/Contents"
  cp .build/Build/Products/Release/漫格.app/Contents/Info.plist "$dir/漫格.app/Contents/"
  touch "$dir/漫格.app/旧版"
  echo old > "$dir/漫格.dmg"
done
if Scripts/package.sh --built --side-by-side; then exit 1; fi

# Fail the final image move after the new app is in place.
cat > bin/mv <<'EOF'
#!/bin/bash
if [[ "${!#}" == "$PWD/dist/漫格.dmg" ]]; then exit 42; fi
exec /bin/mv "$@"
EOF
chmod +x bin/mv
if PATH="$root/bin:$PATH" Scripts/package.sh --built; then exit 1; else test "$?" = 42; fi
test -f dist/漫格.app/旧版
test "$(cat dist/漫格.dmg)" = old
test -f dist/漫格-1.0/漫格.app/旧版
for pass in 1 2; do
  Scripts/package.sh --built
  codesign --verify --strict --deep dist/漫格.app
  # The legacy ICNS alone still signs successfully but loses the InkCat asset catalog.
  test "$(plutil -extract CFBundleIconName raw dist/漫格.app/Contents/Info.plist)" = icon
  test -s dist/漫格.app/Contents/Resources/Assets.car
  test -s dist/漫格.app/Contents/Resources/icon.icns
  hdiutil verify -quiet dist/漫格.dmg
  test ! -e dist/漫格.app/旧版
  test ! -e dist/漫格-1.0
  test ! -e dist/漫格-试用/漫格.app
  test ! -e dist/漫格-试用/漫格.dmg
  test -f dist/漫格-试用/手稿.sbe
  test -f dist/漫格-资料/手稿.sbe
  test -f outside/漫格.dmg
  test -z "$(find .build -maxdepth 1 -type d -name 'package.*' -print)"
done
echo '✓ 单版本打包、连续替换、失败回滚、清理暂存与保护无关文件'
