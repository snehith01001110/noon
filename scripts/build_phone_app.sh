#!/bin/bash
# PH22: builds the iPhone app and its two extensions for the simulator, unsigned, so a
# change that breaks it is seen here (in verify.sh app). Nothing is installed or opened.
# Usage: scripts/build_phone_app.sh [derived data folder]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
derived="${1:-build/phone-app}"
bash scripts/build-noon-link-xcframework.sh
log="$(mktemp -t noon-phone-app)"
trap 'rm -f "${log}"' EXIT
if ! xcodebuild -project noon-phone/NoonPhone.xcodeproj -scheme NoonPhone -configuration Debug \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "${derived}" ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build > "${log}" 2>&1; then
    grep -E "error:|BUILD FAILED" "${log}" | sort -u >&2 || tail -30 "${log}" >&2
    echo "build_phone_app: the iPhone app doesn't build" >&2
    exit 1
fi
echo "build_phone_app: built"
