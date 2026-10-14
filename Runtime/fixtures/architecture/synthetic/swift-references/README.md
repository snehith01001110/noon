# swift-references (synthetic)

SM23 on a one-target Xcode app (`objectVersion = 77`, one synchronized folder
`App`) and a SwiftPM package.

- **Inside the target:** `Views` and `Engine` use `Model`'s types through
  explicit annotations (`let store: Store`, `var store: Store?`), so each is a
  `references` relation to `Model`. `Model`'s `let cache: Cache` is ambiguous
  (both `Views` and `Engine` declare `Cache`): no relation, a
  `swift_ambiguous_types` note. SDK types (`String`, `Int`, `Date`) are
  unresolved, as are all references outside the module.
- **Remote packages:** the app links `Sparkline` (an
  `XCRemoteSwiftPackageReference`), and the `Kit` target links `Charts`
  through `.product(name: "Charts", package: "charts")` on a
  `.package(url:from:)` dependency. Each is an `external_endpoint` with a
  labelled `references` from the target.
- The `*Part*.swift` files only make the three folders large enough to be
  source groups (24 sources under `App`).
