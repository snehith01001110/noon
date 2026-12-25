# Atlas SwiftTerm snapshot

Source: [SwiftTerm 1.21.0](https://github.com/migueldeicaza/SwiftTerm/tree/v1.21.0),
commit `222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5`. The complete library source,
Metal shader resource and MIT license are retained. Standalone tools and upstream
tests are not included; Atlas runs its own terminal acceptance and renderer
regressions.

`provenance/Package.upstream.swift` preserves the original manifest. Atlas's
manifest exposes only the macOS library and its existing shader resource; the
unused executables/documentation plugin and their dependencies are omitted. So is
the plugin that describes the build from Git, which would describe Atlas's
repository: `SwiftTermBuildInfo.swift`, the one file the patch adds, says what the
plugin says for the release tag (a program that asks for the terminal's version is
answered with it).

`provenance/atlas.patch` contains the only library-source changes.

The macOS `scrollWheel` override is open so Noon's SSH terminal can ask its
helper for earlier retained output when the user scrolls up at the start of
the visible history.

**Conceal (SGR 8):**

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

**Smooth trackpad scrolling:** precise (trackpad) deltas on the normal screen
move the scrollback by points instead of whole rows. The AppKit renderer draws
with a sub-row offset (`smoothScrollOffset`, always below one cell height) and
one extra partly visible row; the caret, mouse hit-testing and IME character
index apply the same offset, and any invalidation repaints the whole view while
offset. Line scrolls (wheel notches, scroller, keyboard, Scroll to Latest) land
on whole rows. The alternate screen, mouse-reporting applications and the Metal
path keep upstream row-based behavior. Atlas's `Package.swift` also builds the
library with `-O` in Debug, since an unoptimized full redraw takes about 3.5x
longer and drops frames while scrolling. `TerminalSmoothScrollTests.swift`
covers it.

**Links (TL3):** a press on a link that a click opens belongs to the terminal:
the program that has the mouse is told neither the press, the drag nor the
release (upstream sent it the press alone). The link opens only when the button
comes up on the same link it went down on, less than 4 pt away. A printed
link's `params` say which of its characters was clicked (`linkOffsetKey`),
since the pattern can run over several words. The pattern for printed paths:

- takes the whole word after a space inside a path (upstream ended at that
  word's last `/` or `.`, so `Application Support/x/a.rs:42` lost `rs:42`);
- stops at a space after a file extension, or before another path or `&&`;
- takes folders in brackets (`app/[id]/page.tsx`, `(group)/`) and a compiler's
  `(12,3)`, in an atomic group (without it `f(1)f(1)…` took exponential time);
- looks for a path only where one can start. Upstream retried at every character
  and folder: 8,000 characters of `a/a/a/…` took 2.7 s on the main thread, now
  10 ms, with the same links on 3.3 million random lines.

`TerminalLinkTests.swift` covers it.

**Keys:** upstream 1.21 sends Shift, Option and Control with an arrow or function
key as xterm does; before, most sent nothing or a bare `ESC`. What moved, scrolled or
deleted at a shell stays as it was, in both views, since zsh and bash don't know the
new sequences and type the end of them:

- Option-Left and Option-Right, with Shift or without, send `ESC b` and `ESC f`, the
  only word moves zsh and bash bind (upstream: `CSI 1;3D` and `C`). A program using the
  Kitty keyboard still gets the key itself.
- The number pad types its numbers, and its Enter a return, also after a shell asks
  for the application keypad, as oh-my-zsh does (xterm with Num Lock on).
- Page Up and Page Down, with Shift or without, scroll the scrollback at any shell; a
  full-screen program gets them (upstream sent the key with Shift, or once application
  cursor keys were on).
- Shift-Forward Delete deletes.

`TerminalKeyTests.swift` covers it.

**The iOS keyboard key:** `TerminalAccessory.onKeyboardKey`, when set, is what
the key bar's keyboard key does instead of showing the function-key pad, and
labels the key "Hide Keyboard". Unset, the bar is upstream's. Noon for iPhone
sets it; its other changes to the iOS view are in its own subclass
(`noon-phone/NoonPhone/PhoneTerminalView.swift`).

**Printing without a link:** upstream 1.21 looks for an open hyperlink at each
character, through a closure that holds the terminal. `handlePrint` asks once for
each run of text instead: 64 KiB of agent output took 2.25 ms instead of 1.6
(`scripts/measure_terminal_path.sh`, whose bar is 2). `anOpenLinkCoversItsOwnText`
covers links themselves.

**No run-time exclusivity checks (SP1):** Atlas's `Package.swift` builds the
library with `-enforce-exclusivity=unchecked` in every configuration (a build
setting, not a source change). The checks were about a quarter of parsing a
busy 64 KiB page of output on the main thread (2.0 → 1.5 ms, `-O`,
`scripts/measure_terminal_path.sh`, which builds SwiftTerm the same way). Static
exclusivity diagnostics still apply at compile time; an overlapping access
SwiftTerm made at run time would no longer trap.

`scripts/check_swiftterm_vendor.py` reverses the recorded patch in a temporary
copy and verifies every upstream library/license hash. The full gate runs it.

To take a new version: commit upstream's old and new `Sources/SwiftTerm` to a
scratch repository, apply `atlas.patch` to the old one and merge it into the new
one, then record the new patch and hashes. Read upstream's whole diff of the views
as well: a merge without conflicts can still draw or send something new. Compare
what every key sends before and after, and run `TerminalOutputFuzzTests` for a few
minutes (`NOON_FUZZ_SECONDS`).
`TerminalConcealTests.swift` covers render data, wide/composed/custom glyphs,
decorations, selection/inverse/link attributes, reveal and the AppKit caret.
Native Atlas screenshots are required separately; Metal runtime acceptance must
be recorded independently of a successful compilation.

SH3 adds an opt-in `LocalProcess` exit-order policy for SSH authentication:
`deliverExitAfterOutput` drains the PTY's pending output and EOF before the
exit callback, so a fast host-key failure cannot lose its final warning. The
default remains unchanged for existing terminals. AtlasTerminal's SSH tests
exercise fast failures, interactive prompts and cancellation/reaping.
