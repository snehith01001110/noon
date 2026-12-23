#!/bin/bash
# FF1: a search result opened in the editor (scripts/test_search_reveal.swift), off screen.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
source scripts/editor_sources.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-search-reveal.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" "${editor_sources[@]}" \
    scripts/test_search_reveal.swift -o "$task_directory/search-reveal-fixture"
"$task_directory/search-reveal-fixture"
