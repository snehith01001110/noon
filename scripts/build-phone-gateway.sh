#!/bin/bash
set -euo pipefail
# PH7: Noon for iPhone's gateway (noon-phone/link, docs/PHONE_ANYWHERE_SPRINT.md),
# built and signed beside atlas-runtime the same way.
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
cd "${SRCROOT}/noon-phone/link"
if ! command -v cargo >/dev/null; then
  echo 'error: Noon requires Rust. Install rustup, then reopen Xcode.' >&2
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
    *) echo "error: Unsupported gateway architecture: $arch" >&2; exit 1 ;;
  esac
  # The gateway's minimum macOS is the project's MACOSX_DEPLOYMENT_TARGET,
  # which Xcode exports and rustc and the cc crate (ring's C) read; cargo
  # rebuilds both when it changes. Fail rather than ship a runtime that needs
  # a different macOS than the app.
  cargo build --locked --target "$target" "${flags[@]}" --features portmapper --bin noon-phone-gateway
  binary="target/$target/$profile/noon-phone-gateway"
  if [[ -n "${MACOSX_DEPLOYMENT_TARGET:-}" ]]; then
    want="${MACOSX_DEPLOYMENT_TARGET}"; [[ "$want" == *.* ]] || want="$want.0"
    built="$(/usr/bin/vtool -show-build "$binary" 2>/dev/null | awk '$1 == "minos" { print $2; exit }')"
    if [[ "$built" != "$want" ]]; then
      echo "error: noon-phone-gateway is built for macOS ${built:-unknown}, expected $want" >&2
      exit 1
    fi
  fi
  binaries+=("$binary")
done
output="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/noon-phone-gateway"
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
