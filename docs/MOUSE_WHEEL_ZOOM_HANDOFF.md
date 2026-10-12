# Map mouse-wheel zoom

User requested mouse scroll wheel zoom without a modifier. Reviewed source
`e0ff5c9` distinguishes non-precise wheel events from precise trackpad scrolling
in CanvasGestureView: mouse wheel zooms at the cursor; trackpad scroll pans;
Command-scroll and pinch keep zooming. Wheel sensitivity is 0.04, precise
Command-scroll sensitivity remains 0.015. Accessibility help describes this.

Private Debug build/signature passed (`build/MouseWheelEvidence/build.log`),
using existing R1 private derived data and bundle ID. The prior app is preserved
at `build/MouseWheelBefore/Atlas.app`. Fresh no-history Sol6.1/High reviewer PASS,
no required findings: `build/MouseWheelReview/review.md`. Standing user-declared
override applies; parent model/effort remains unverified.

Computer-use scrolling panned the private map with zoom staying at 93%, confirming
the precise-scroll route. Tool cannot establish physical mouse-wheel or pinch
acceptance; user checks wheel-up/down over both cards and background with Xcode
Cmd-R. Owned test app was closed; production was untouched.

Runtime/Core are unchanged; existing backend results retain their scope. The
previous signed Release ZIP contains `907484b` UI and predates this fix. Rebuild
the Release candidate after the UI feedback batch, before notarization/publication;
do not distribute the older ZIP as containing this change.
