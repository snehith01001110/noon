# Map text and toolbar alignment — October 15

The user reported soft map text during zoom and misaligned text in the project
picker, Find in Workspace and New Task. They asked to put the fix on main and
will test the UI themselves.

## Result

System cards, boundary ports and agent cards now receive their displayed frame
sizes directly. Fonts, insets, row heights, label gaps, badge sizes and decoration
scale with zoom inside those frames. The three whole-card `scaleEffect` calls
are removed, so text is laid out at the displayed size rather than transformed
after rendering. World geometry, viewport math, culling, navigation, selection,
pan gestures and activity callbacks are unchanged. Unscaled project headers and
Canvas edge/group labels retain their existing behavior.

The outer canvas and native gesture surface are explicitly bounded to the pane,
including the SwiftUI hit-test shape. Display-sized cards may exceed that pane
at high zoom without expanding clipping or taking input from adjacent panes.

The three toolbar controls share a 20-point centered content box, 13-point medium
text and regular native control sizing. Icons have explicit centered bounds.
The scope control uses a native Menu with an inline Picker to retain selection
checkmarks and keyboard behavior, with a custom centered label and chevrons.
Find and New Task keep their original actions, availability and menu shortcuts.

## Checks

Logs: `build/TextRendering/` in the implementation workspace.

| Command | Result |
| --- | --- |
| `swift test --package-path Core --filter 'viewport\|scene'` | Exit 0, 3 tests: zoom anchoring/inverse/pan/limits, fit, scene determinism |
| `bash scripts/test_architecture_map.sh` | Exit 0: map controller, outline, navigation, packing, hit tests, overlay, Find, reveal, layout failure/retention |
| Private ad-hoc Debug `xcodebuild` | Exit 0, `BUILD SUCCEEDED`; see `build.log` |
| Incremental Debug rebuild after containment repair | `BUILD SUCCEEDED`; see `build-repair.log` |
| `codesign --verify --deep --strict build/TextRendering/Debug/Build/Products/Debug/Atlas.app` | Exit 0 |
| `git diff --check` | Exit 0 |

Build command:

```sh
xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug \
  -derivedDataPath build/TextRendering/Debug \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.textrendering build
```

No GUI testing or app launch. User acceptance is pending: zoom in/out at
fractional scales; inspect card names, previews, ports and agent labels; check
toolbar vertical centering, long project names, scope selection, Find and New
Task, including keyboard use. Small text will still become small when zoomed
far out. No new rendering benchmark or performance claim.

## Model, review and integration

Parent model/effort remain unverified. Before implementation the user explicitly
overrode the map's Claude Opus 5.5 / High recommendation: "override. use this
model and effort. make the fix." The override covers this fix and review.
Fresh independent review will use the standing GPT-6.1 Sol / High setup with no
inherited conversation, source inspection and targeted probes as needed.

Implementation baseline: `50553b4`; frozen implementation: `eea4c2f`.
Fresh independent source review found one P2: displayed card frames could expand
the canvas ZStack at high zoom, extending drawing/input beyond its pane. Repaired
with explicit pane-sized frames for the stack and native input surface plus a
rectangular SwiftUI hit-test shape. Review evidence preserves the original
finding in `build/TextRendering/review.md`; independent repair confirmation
**PASS**, no other concrete source regressions found. The reviewer also checked
positive native font metrics across the supported tiny/fractional/high zoom
range without claiming a SwiftUI visual pass.

The unchanged Core/map checks are reusable after this view-only containment
repair. The repaired source rebuilt successfully. The builds have only existing
SwiftTerm vendor and Xcode bundle-creator warnings; no Atlas source warning was
reported.

Reviewed source and repair are integrated into local main at `761ac2b` and pushed
to `origin/main` per the user's explicit request (push exit 0,
`afead74..761ac2b main -> main`). This also advances the remote through the
previously integrated local-main history. The final documentation checkpoint
does not alter tested source. Visual acceptance remains with the user; rebuild
from main to test. No app launch, production interruption or release publication.
