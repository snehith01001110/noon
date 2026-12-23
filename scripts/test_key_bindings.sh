#!/bin/bash
# KB0: the window's shortcuts off screen (no window is shown): real key events through
# the key router, with a file's text, its find bar, a text field, a terminal's stand-in
# or nothing holding the keyboard. Which key means what, ⌘K sequences and their note,
# input methods, sheets and other windows, and other keyboard layouts. test_key_cursors.swift:
# several cursors (KB5), against what the text view does with each alone. test_key_folds.swift:
# folding (KB6), its layout against a fresh view's after random edits. test_key_views.swift:
# two views of one text, as in the split editor (KB7).
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
source scripts/editor_sources.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-key-bindings.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" "${editor_sources[@]}" \
    Atlas/Models/KeyRouter.swift scripts/test_key_bindings.swift scripts/test_key_cursors.swift scripts/test_key_folds.swift scripts/test_key_views.swift -o "$task_directory/key-bindings-fixture"
"$task_directory/key-bindings-fixture"
