#!/bin/bash
# PV1–PV3: a Markdown or SVG file beside its preview, off screen: what the page draws, the
# panes scrolling together, places kept through edits and rewrites, links and pictures
# (nothing on the web is fetched), text made to stall the window, and what typing costs in a long file.
# --render DIR writes the panes as pictures instead, from made-up text;
# case names run those alone. PDFs and pictures: test_file_previews_viewers.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/harness_modules.sh
source scripts/editor_sources.sh
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-file-previews.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
harness_module "$task_directory" AtlasCore -swift-version 6
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore \
    -Xlinker -rpath -Xlinker "$task_directory" "${editor_sources[@]}" Atlas/Models/PreviewModel.swift Atlas/Models/WholeFileModel.swift Atlas/Models/SVGDrawing.swift \
    Atlas/Views/MarkdownPageText.swift Atlas/Views/MarkdownPreviewView.swift Atlas/Views/SplitPreview.swift \
    Atlas/Views/PDFPreview.swift Atlas/Views/ImagePreview.swift \
    scripts/test_file_previews_support.swift scripts/test_file_previews_viewers.swift scripts/test_file_previews.swift -o "$task_directory/file-previews-fixture"
"$task_directory/file-previews-fixture" "$@"
if [ $# -eq 0 ]; then # scroll bars as with a mouse, whatever this Mac has
    "$task_directory/file-previews-fixture" scrollBars -AppleShowScrollBars Always
fi
