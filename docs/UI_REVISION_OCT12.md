# October 12 UI revision

User-requested R2/R5 usability revision, superseding the earlier deferral of broad visual polish. Parent uses the standing user-declared GPT-6.1 Sol / High campaign override; active parent model/effort are unverified. Fresh independent source review passed through `b4e3b0e`, now integrated into local `main`. Review: `build/UIRevision/review.md`.

## Contract and implementation

- Explicit scope navigation frames the current project/all-project bounds; clears graph selection from the previous scope while preserving selected session, running processes, saved node positions and session detail state.
- Blank map clicks clear graph highlights and details. Escape invokes the graph inspector’s close action. Terminal Escape remains owned by the provider.
- Native multiline task editors: Return/keypad Enter/Command-Return submit, Shift/Option-Return insert a newline, input-method composition does not submit. Guarded submission retains text on failure and only clears matching successfully submitted quick-task text.
- Legacy project snapshots expose an additive missing-folder-confirmation flag. UI offers original-folder confirmation before launch using existing explicit registration; no automatic historical identity capture, schema change or weakening of Git/workspace validation. Launch sheets remain open on failure/cancellation.
- Graphite surfaces, clearer contrast and blue accents, inset composer, 30-point inspector/map icon controls, more legible graph/sidebar labels, larger native primary controls and standard unified toolbar. System UI font, 13-point system monospaced terminal text and a legible 16-color ANSI palette; no font downloads or new terminal renderer.
- Common connection/repository/map failures receive actionable explanations. Inline failures retain technical details; global alert supports copying the original diagnostic. Failed map loading exposes Refresh Map.

Design references: [Apple buttons](https://developer.apple.com/design/human-interface-guidelines/buttons), [designing for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos), [Apple fonts](https://developer.apple.com/fonts/) (SF Pro for interface text; SF Mono is used in Xcode coding environments). HIG canonical pages required JavaScript; Apple search extracts and the full fonts page informed the decisions.

## Checks and evidence

Evidence folder: `build/UIRevision`. All automated repositories/data are disposable. Private app bundle ID `dev.thenoonlight.atlas.ui-revision`, built under `build/UIRevision/DerivedData`, uses its own application-support directory. Production/Current and real repositories were not used.

- `xcodebuild -project atlas.xcodeproj -scheme atlas -configuration Debug -derivedDataPath build/UIRevision/DerivedData PRODUCT_BUNDLE_IDENTIFIER=dev.thenoonlight.atlas.ui-revision build`: exit 0 on final `b4e3b0e`; `codesign --verify --deep --strict` also exit 0.
- `cargo fmt --manifest-path Runtime/Cargo.toml --check`; `cargo clippy --locked --manifest-path Runtime/Cargo.toml --all-targets -- -D warnings`; `cargo build --locked --manifest-path Runtime/Cargo.toml`: exit 0.
- `ATLAS_TEST_TMPDIR="$PWD/build/test-fixtures" python3 scripts/test_repository_identity.py`: exit 0, 16 passed / one actual-archive check skipped initially. Includes replacement/refusal, retained history, explicit recovery, live control, concurrent worker identity and restart checks. Targeted `RepositoryIdentityTests.test_actual_archive_upgrade_explicit_binding_and_downgrade_retention` subsequently passed with the hash-verified pre-A12 runtime recorded in `build/R5Evidence/archives.json`; all 17 identity tests are covered, no outstanding migration skip.
- `ATLAS_RUNTIME="$PWD/Runtime/target/debug/atlas-runtime" swift test --package-path Core`: exit 0, 124 passed including additive-field compatibility.
- `bash scripts/test_layout_workspace.sh`: exit 0, layout checks plus new scope-framing/deselection/session-preservation regression.
- `bash scripts/test_graph_shell.sh`: exit 0, 18 graph fixtures plus 46 refresh-publication fixtures. Initial old fixture selected a relationship before explicit scope navigation; updated its order to preserve its snapshot-expansion contract under the requested new navigation behavior.
- `swiftc -parse-as-library Atlas/Views/AtlasTheme.swift Atlas/Views/PromptEditor.swift scripts/test_prompt_editor.swift -o build/UIRevision/prompt-editor-test` then executable: exit 0, Return/Command-Return/keypad Enter, Shift-Return, text retention and IME checks. First probe found Shift-Return was not inserting a newline; explicit native insertion fixed it.
- Three affected Terminal real-PTY/control tests: exit 0 (`controlFailuresForLiveOrUnknownSessionsAreNotHidden`, `controlsRacingAnObservedExitReconcileWithoutGlobalErrors`, `realPTYStartupQuerySurvivesPreparingSnapshotBeforeFirstHostAttachment`). `bash scripts/test_session_inspector.sh`: exit 0, six fixtures.

## Bounded native inspection

Using the [computer-use skill](/Users/nayak/.codex/plugins/cache/openai-bundled/computer-use/1.0.1000816/skills/computer-use/SKILL.md), inspected only the private app with two disposable JavaScript repositories. Observed centered project → All Projects navigation without Fit, blank-map deselection, Escape closing details, inset chat composer and graph inspector, and successful explicit folder confirmation removing the legacy banner. No provider request was submitted. Initial map inspections briefly timed out, then recovered on background refresh; diagnosis remains unestablished, consistent with the earlier private-app timeout observation. Two process-sample attempts produced no stack because the short-lived children had ended; no further tooling investigation.

Final native follow-up verified the larger toolbar, two-line task entry (Shift-Return inserts; Return saves a Shell draft exactly once), retained instructions/sheet after a deliberately invalid executable, and final terminal font/ANSI contrast using clearly labeled synthetic shell output. The final synthetic session exited normally; no authenticated provider request ran. Images: `build/UIRevision/final-terminal.png` before palette, `final-terminal-palette.png` after. All owned private app/runtime processes were closed; fixture files/history retained.

Independent review initially blocked `a07c8b2` because SwiftUI button shortcuts bypassed the native editor’s IME guard. Repair `29d62c6` removes competing shortcuts and extends the native fixture through hosted window key-equivalent dispatch; reviewer independently re-executed it successfully. It also clears stale retry/cancel errors and reveals saved drafts in Agents. Final palette review passes at `b4e3b0e`; first palette compile used UInt8 where SwiftTerm requires UInt16, fixed without changing color values. Final matching build/signature and affected real-PTY startup regression exit 0. No unrelated suites repeated after these UI-only repairs.

 User aesthetic acceptance, authenticated Claude/Codex conversation, physical keyboard/trackpad feel, full accessibility, final release regression/notarization/install acceptance remain pending. This revision does not certify the old release artifact.
