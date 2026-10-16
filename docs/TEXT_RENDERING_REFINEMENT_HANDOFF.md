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
| Private ad-hoc Debug `xcodebuild` | Running; see `build.log` |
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

Implementation baseline: `50553b4`. Source review and main integration pending.
