#!/bin/bash
# PH9: NoonLink (noon-phone/link) for Noon for iPhone, as
# noon-phone/NoonPhoneKit/NoonLinkFFI.xcframework (not in Git): the iPhone, the
# iOS simulator and the Mac (NoonPhoneKit's tests and noon-phone-probe), arm64
# each, release builds. NoonPhoneKit's Package.swift names it, so run this before
# building NoonPhoneKit or noon-phone/NoonPhone.xcodeproj; cargo rebuilds only
# what changed.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
link=noon-phone/link
out=noon-phone/NoonPhoneKit/NoonLinkFFI.xcframework
manifest="${link}/Cargo.toml"
target_dir="$(cd "${link}" && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')"

if command -v rustup > /dev/null; then
    installed="$(rustup target list --installed)"
    for target in aarch64-apple-ios aarch64-apple-ios-sim; do
        grep -qx "${target}" <<< "${installed}" || {
            echo "build-noon-link-xcframework: Rust can't build for ${target} yet: rustup target add aarch64-apple-ios aarch64-apple-ios-sim" >&2
            exit 1
        }
    done
fi

export IPHONEOS_DEPLOYMENT_TARGET=17.0
export MACOSX_DEPLOYMENT_TARGET=14.0
cargo build --locked --release --lib --manifest-path "${manifest}" \
    --target aarch64-apple-ios --target aarch64-apple-ios-sim --target aarch64-apple-darwin

staging="$(mktemp -d -t noon-link-xcframework)"
trap 'rm -rf "${staging}"' EXIT
mkdir -p "${staging}/headers"
cp "${link}/include/noon_link.h" "${link}/include/module.modulemap" "${staging}/headers/"
args=()
for target in aarch64-apple-ios aarch64-apple-ios-sim aarch64-apple-darwin; do
    library="${target_dir}/${target}/release/libnoon_link.a"
    [[ -f "${library}" ]] || { echo "build-noon-link-xcframework: ${library} is missing" >&2; exit 1; }
    args+=(-library "${library}" -headers "${staging}/headers")
done
# Made beside it, then swapped in, so a failure leaves the old one whole.
xcodebuild -create-xcframework "${args[@]}" -output "${staging}/NoonLinkFFI.xcframework" >/dev/null
rm -rf "${out}"
mv "${staging}/NoonLinkFFI.xcframework" "${out}"
echo "build-noon-link-xcframework: ${out}"
