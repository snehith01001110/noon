#!/bin/bash
# The Developer ID Release build of Noon from --source into <out>/Release.
source "$(dirname "$0")/common.sh"
cd "$SOURCE" || exit 1
git rev-parse HEAD > "$OUT/source.txt"
python3 scripts/generate-notices.py --check > "$OUT/notices-check.log" 2>&1; echo "notices check exit $?"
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
exit "$code"
