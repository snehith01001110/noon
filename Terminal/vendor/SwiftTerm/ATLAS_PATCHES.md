# Atlas SwiftTerm snapshot

Source: [SwiftTerm 1.18.0](https://github.com/migueldeicaza/SwiftTerm/tree/v1.18.0),
commit `7691f85b222a67a66b58499e1b2647443cf0dda7`. The complete library source,
Metal shader resource and MIT license are retained. This is the same revision
Atlas previously fetched remotely. Standalone tools and upstream tests are not
included; Atlas runs its own terminal acceptance and renderer regressions.

`provenance/Package.upstream.swift` preserves the original manifest. Atlas's
manifest exposes only the macOS library and its existing shader resource; the
unused executables/documentation plugin and their dependencies are omitted.

`provenance/atlas-conceal.patch` contains the only library-source changes:

- SGR 8 cells render as spaces, preserving cell widths, backgrounds and selection.
- Concealed cells omit underline, strikethrough and hyperlink decorations.
- The AppKit block cursor renders a blank instead of a concealed ordinary or
  Powerline glyph. The Metal block-cursor path retains the cursor rectangle and
  omits the concealed glyph vertices.

The stored emulator characters, styles, terminal protocol, output bytes,
copy/selection semantics and process ownership are unchanged. SGR 28 restores
normal rendering for subsequent characters. This is terminal display behavior,
not a secrecy boundary for stored output or clipboard copies. The patch targets
Atlas's macOS renderer; iOS caret behavior is outside this app's support scope.

`scripts/check_swiftterm_vendor.py` reverses the recorded patch in a temporary
copy and verifies every upstream library/license hash. The full gate runs it.
`TerminalConcealTests.swift` covers render data, wide/composed/custom glyphs,
decorations, selection/inverse/link attributes, reveal and the AppKit caret.
Native Atlas screenshots are required separately; Metal runtime acceptance must
be recorded independently of a successful compilation.
