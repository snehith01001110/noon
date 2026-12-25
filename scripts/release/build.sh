#!/bin/bash
# The Developer ID Release build of Noon from --source into <out>/Release.
source "$(dirname "$0")/common.sh"
cd "$SOURCE" || exit 1
git rev-parse HEAD > "$OUT/source.txt"
python3 scripts/check_dependencies.py --release-tools || exit $?
python3 scripts/generate-notices.py --check --release > "$OUT/notices-check.log" 2>&1
code=$?
echo "notices check exit $code"
# A release never ships notices that don't match what it is built from.
[ "$code" -eq 0 ] || { cat "$OUT/notices-check.log" >&2; exit 1; }
rm -rf "$OUT/Release"
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Release -derivedDataPath "$OUT/Release" \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" \
  DEVELOPMENT_TEAM="$TEAM" OTHER_CODE_SIGN_FLAGS=--timestamp build > "$OUT/release-build.log" 2>&1
code=$?
echo "release build exit $code"
if [ "$code" -eq 0 ]; then
  python3 scripts/check_remote_resources.py "$OUT/Release/Build/Products/Release/Noon.app/Contents/Resources/remote" \
    --installer "$SOURCE/scripts/remote/install.sh" > "$OUT/remote-resources.json" 2>&1
  code=$?
  echo "Linux resource check exit $code"
fi
if [ "$code" -eq 0 ]; then
  python3 scripts/release/dependency-sources.py --source "$SOURCE" \
    --sparkle "$OUT/Release/SourcePackages/checkouts/Sparkle" --out "$OUT" > "$OUT/dependency-sources.log" 2>&1
  code=$?
  echo "dependency sources exit $code"
fi
if [ "$code" -eq 0 ]; then
  # PL23: each release keeps its debug symbols, so a crash report sent from it can be read.
  mkdir -p "$OUT/symbols"
  find "$OUT/Release/Build/Products/Release" -maxdepth 1 -name '*.dSYM' -exec cp -R {} "$OUT/symbols/" \;
  ls "$OUT/symbols" | grep -q 'Noon.app.dSYM' && echo "symbols kept" || { echo "Noon.app.dSYM missing"; code=1; }
fi
exit "$code"
