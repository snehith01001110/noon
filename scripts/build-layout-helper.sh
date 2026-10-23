#!/bin/bash
# Xcode Run Script phase: builds the atlas-layout helper with SwiftPM and embeds it next to
# the app executable, signed with the hardened runtime and only the JIT entitlement in
# Helpers/AtlasLayout/atlas-layout.entitlements. The ELK bundle and its notices are copied
# separately as the Resources/elk folder reference.
set -euo pipefail
cd "${SRCROOT}"
for arch in ${ARCHS}; do
  if [[ "$arch" != arm64 ]]; then echo "error: atlas-layout is built for Apple Silicon (arm64) only, not $arch" >&2; exit 1; fi
done
# SwiftPM chooses its own SDK and flags; Xcode's exported build settings must not leak in.
build=(env -i HOME="${HOME}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${TMPDIR:-/tmp}" DEVELOPER_DIR="${DEVELOPER_DIR}"
  /usr/bin/xcrun swift build -c release --arch arm64 --package-path Helpers/AtlasLayout --product atlas-layout)
"${build[@]}"
binary="$("${build[@]}" --show-bin-path)/atlas-layout"
output="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/atlas-layout"
mkdir -p "$(dirname "$output")"
cp "$binary" "$output"
# SwiftPM records build-machine toolchain rpaths; the helper links only system libraries.
# Full path text (it may contain spaces, e.g. "/Applications/Xcode 27.app/..."), without the "(offset N)" suffix.
/usr/bin/otool -l "$output" | /usr/bin/awk '/cmd LC_RPATH/ {getline; getline; sub(/^ *path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print}' | while IFS= read -r rpath; do
  case "$rpath" in
    /usr/lib/*|@*) ;;
    *) /usr/bin/install_name_tool -delete_rpath "$rpath" "$output" ;;
  esac
done
# Notarization needs a secure timestamp on every nested executable; an ad hoc
# signature can't carry one.
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
entitlements="${SRCROOT}/Helpers/AtlasLayout/atlas-layout.entitlements"
if [[ "$identity" == "-" ]]; then
  /usr/bin/codesign --force --options runtime --entitlements "$entitlements" --sign - "$output"
else
  /usr/bin/codesign --force --options runtime --timestamp --entitlements "$entitlements" --sign "$identity" "$output"
fi
