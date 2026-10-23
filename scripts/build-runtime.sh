#!/bin/bash
set -euo pipefail
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
cd "${SRCROOT}/Runtime"
if ! command -v cargo >/dev/null; then
  echo 'error: Atlas requires Rust. Install rustup, then reopen Xcode.' >&2
  exit 1
fi
profile=debug
flags=(--profile dev)
if [[ "${CONFIGURATION}" == Release ]]; then profile=release; flags=(--profile release); fi
binaries=()
for arch in ${ARCHS}; do
  case "$arch" in
    arm64) target=aarch64-apple-darwin ;;
    x86_64) target=x86_64-apple-darwin ;;
    *) echo "error: Unsupported runtime architecture: $arch" >&2; exit 1 ;;
  esac
  cargo build --locked --target "$target" "${flags[@]}"
  binaries+=("target/$target/$profile/atlas-runtime")
done
output="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/atlas-runtime"
mkdir -p "$(dirname "$output")"
if [[ ${#binaries[@]} == 1 ]]; then cp "${binaries[0]}" "$output"; else /usr/bin/lipo -create "${binaries[@]}" -output "$output"; fi
# Notarization needs a secure timestamp on every nested executable; an ad hoc
# signature can't carry one.
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
if [[ "$identity" == "-" ]]; then
  /usr/bin/codesign --force --options runtime --sign - "$output"
else
  /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$output"
fi
