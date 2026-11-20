#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-prompt-editor.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" Atlas/Views/PromptEditor.swift Atlas/Views/AtlasTheme.swift \
    scripts/test_prompt_editor.swift -o "$task_directory/prompt-editor-fixture"
"$task_directory/prompt-editor-fixture"
