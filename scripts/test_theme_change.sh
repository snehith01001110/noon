#!/bin/bash
# TH1: an open file with unsaved text when the user picks another theme, off screen.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
source scripts/editor_sources.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-theme-change.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" "${editor_sources[@]}" \
    scripts/test_theme_change.swift -o "$task_directory/theme-change-fixture"
"$task_directory/theme-change-fixture"
