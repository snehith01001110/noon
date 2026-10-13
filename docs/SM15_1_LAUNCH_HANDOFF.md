# SM15.1 — the runtime launch: handoff

**Result:** the Atlas map shows the app launching its bundled runtime, a
`launches` relation from the Xcode target `atlas` to the `atlas-runtime` Cargo
binary. The script phase that embeds the runtime stays unresolved, with its
reason. ripgrep's case now checks the full tier: no web, Compose or code-level
records.

SM15 is split:
- **SM15.1 (this):** the launch, the unresolved embedding, and ripgrep's full
  tier.
- **SM15.2:** the Swift/Rust dependency lens. The user chose package-level
  dependencies for v1 (October 13), so file-level imports are post-release
  backlog.

Model: Claude Opus 5.5 / xhigh (session metadata), matching the plan's Opus
5.5 / high tag.

## Oracle facts

- **atlas:** the facts were already written from source review (SM03):
  - `launches` app → runtime-bin;
  - the `scripted_build_unresolved` note on the phase.

  Its completeness now runs, and passes.
- **ripgrep:** the scope changed from `declarations` to `full`. The full tier
  adds no records, so the existing facts and completeness hold for it.

## Runtime

**`process_launch`** (`architecture/launch.rs`, VERSION 1, full tier, part of
the code level). The rule is in PROTOCOL: a literal auxiliary-executable
lookup whose value reaches a `Process` launch, either directly or through one
uniquely declared initializer. The target must be exactly one Cargo binary of
that name; the source, exactly one target compiling the file. No name decides
a role.

The Atlas chain:
1. `AtlasStore.swift:160` looks up `"atlas-runtime"`.
2. `:180` passes it to `RuntimeClient(executable:)`.
3. `RuntimeClient.swift:35` (the initializer), `:9` (`Process()`), `:36`
   (`executableURL`), `:47` (`run()`).
4. `project.pbxproj:40, 10, 117` (membership).
5. The binary's declaration.

**Syntax errors:** tree-sitter-swift 0.7.3 cannot parse
`if let x = try? await …` (`AtlasStore.swift:275`). Files with errors are
still read, but only error-free statement lists and declarations are used,
and type uniqueness is checked against the text.

**The `xcode` adapter:** every shell-script phase now has a
`scripted_build_unresolved` note with itself as the subject.

## Rust and Swift imports (not in this slice)

The plan says the dependency lens "uses existing Swift/Rust resolution". A
draft wired `rust_index` and `swift_index` into the lens with deterministic
limits. It gave **0 relations** on ripgrep and Atlas:
- **Rust:**
  - The manifest subset rejects any `Cargo.toml` key outside
    `package`/`dependencies`/`workspace`, and package fields beyond name,
    version, edition and build. That excludes `description`, `license` and
    `[dev-dependencies]`, so every corpus crate fails.
  - Custom `[[bin]] path` roots are not followed.
  - Grouped `use a::{b, c}` is not read.
  - Any attribute or macro in a file (`#[derive]`, an inline
    `#[cfg(test)] mod tests {}`) withholds the whole file.
- **Swift:** the type-reference resolution gives nothing across Atlas's owners.

The draft is kept at `build/SM15/rust-swift-lens-draft.patch`. Two ways
forward:
- a new, conservative Rust `use` resolver on the map's own Cargo declarations
  (SM06.2), plus the same for Swift `import`s;
- keep crate- and package-level `references` (already in the dependency lens)
  as the v1 lens for these languages.

This is a scope decision for the user.

## Checks

- Rust 282 (after the repairs), with tests for the chain, rebinding, interpolation, unrun
  processes, direct launches, syntax errors elsewhere and textual counts.
  clippy and fmt are clean.
- Oracles at SM15.1: 21 pass, 1 skipped. Citations: 22 cases OK.
- The Swift validator accepts 42/42 dumps.
- Core 208:
  - the new launch test on the runtime's Atlas full tier (new fixture
    `atlas.full.json`);
  - the Atlas and excalidraw structure fixtures, refreshed. The excalidraw
    refresh also picks up SM14.4's keep order: 182 → 74 files outside the
    budget.
- The projection check (600 files) and the fixture generator check.
- Live suites: worker, protocol, determinism and refresh pass. Task context passes, with its opt-in pre-SM12 migration test skipped.

## Review

One light fresh review of `5247203` confirmed the Atlas chain. It
reproduced four majors end to end on disposable repositories:

1. **A guard with two lookups** followed the first binding for both. Now each
   lookup takes the `let x =` right before it.
2. **Rebindings missed:** capture-list names and tuple or case patterns. Also
   typealiases (and other names) shadowing `T`; a `self.process` merged with a
   local `process`; and a second `executableURL` assignment.
   - Every pattern name, capture name and parameter now counts as a binding.
   - One linear text index counts `class`, `struct`, `actor`, `enum`,
     `protocol`, `typealias`, `func`, `let` and `var` declarations, and
     extensions.
   - Receivers are `self.p` (the property) or `p` (a local bound once,
     otherwise the property).
   - Exactly one `executableURL` assignment is required, and the direct form
     needs the local bound once.
3. **Membership ignored exclusions.** These now make the file uncertain, which
   withholds the claim:
   - synchronized folders with exceptions or explicit file types;
   - SwiftPM manifests naming `exclude` or `sources`, or with versioned
     siblings.
4. **Hostile input took past 120 s**, and each cause is now bounded:
   - **The initializer check** was quadratic: counts are memoized per name and
     charged to the file's node budget. 11,000 assignments now take 75 ms on
     release, down from 125 s.
   - **Membership loops:** duplicate list entries are removed and every step
     counts. A 1 MB pbxproj of repeated entries now takes 8 ms.
   - **The text scan:** a linear index, with names over 256 bytes withheld.
     25 MiB now takes 8 ms.

**Minors:**
- **Fixed:**
  - SwiftPM membership now cites the target's declaration.
  - A Swift file not kept withholds initializer chains.
- **Kept:** the phase note can sort ahead of other Xcode notes past 64
  phases. It is still counted in `omitted_notes`.

**Tests:** new unit tests cover each finding: the two-lookup guard;
captures, tuples and typealiases; a replaced, shadowed or captured process;
SwiftPM `exclude`/`sources`; the text index.

**After the repairs:**
- Rust 281, clippy clean.
- Oracles at SM15.1: 21 pass, 1 skipped.
- The Swift validator accepts 42/42 dumps.
- The Atlas full tier is unchanged apart from envelope fields.
- The worker suite.

**Confirmation round 1** (`4eeeb3f`, fresh release build): all eleven
earlier reproductions pass, and the timings are fast (the 11,000-assignment
file takes 0.4 s, down from a 120 s timeout).

**One major remained, now repaired:** later clauses of `if let`, `guard let`
and `while let` did not count as rebindings, because only the first
`bound_identifier` field was checked.
- **Fix:** an identifier right after a `let`/`var` pattern is a binding.
- **Test:** a new test covers the `if`, `while` and closure-`guard` forms and
  the initializer form. It fails without the fix and passes with it.

**Minor fixed:** each SwiftPM manifest is checked once, cached by path,
instead of once per target.

After the repair: Rust 282, and oracles at SM15.1: 21 pass, 1 skipped.

**Confirmation round 2** (`b468756`, fresh release build): **PASS, no
majors.**
- **The false-launch forms now give no relation:** the `if`, `while` and
  closure-`guard` clause forms, `var`, `case let`, and the initializer form.
- **Lookups are followed under their own names:** a lookup in a later guard
  clause, and two lookups in one guard.
- **Long sibling lists stay linear:** 90,000 statements take 0.6 s.
