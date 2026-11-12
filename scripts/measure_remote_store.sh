#!/bin/bash
# Model-only CLI benchmark; no app launch or windows, only supplied fixture SSH.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ATLAS_PRIVATE_BUILD:?Set the isolated private Debug derived-data folder}"
fixture_build=$(mktemp -d /tmp/noon-sh7-store-build.XXXXXX)
trap 'rm -rf "$fixture_build"' EXIT
products="$ATLAS_PRIVATE_BUILD/Build/Products/Debug"
objects="$ATLAS_PRIVATE_BUILD/Build/Intermediates.noindex/atlas.build/Debug/atlas.build/Objects-normal/arm64"
model_objects=()
for source in Atlas/Models/*.swift; do model_objects+=("$objects/$(basename "${source%.swift}").o"); done
swiftc -swift-version 6 -parse-as-library -target arm64-apple-macos14.0 \
  -I "$products" -F "$products" -framework Sparkle -framework Metal -framework QuartzCore \
  -Xlinker -rpath -Xlinker "$products" scripts/measure_remote_store.swift \
  "${model_objects[@]}" "$objects/AtlasTheme.o" "$objects/AtlasSettingsView.o" \
  "$products/AtlasCore.o" "$products/AtlasTerminal.o" "$products/SwiftTerm.o" -o "$fixture_build/measure-remote-store"
"$fixture_build/measure-remote-store" "$@"
