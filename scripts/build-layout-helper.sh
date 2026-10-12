#!/bin/bash
# Xcode Run Script phase: builds the atlas-layout helper with SwiftPM and embeds it next to
# the app executable, signed with the hardened runtime and no entitlements. The ELK
# bundle and its notices are copied separately as the Resources/elk folder reference.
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
/usr/bin/codesign --force --options runtime --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$output"
