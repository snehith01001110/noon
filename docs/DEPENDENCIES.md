# Dependency checks

Run `scripts/verify.sh static` for the offline inventory. The first run on a
fresh checkout needs `cargo fetch --locked` for Runtime, noon-phone/link,
and noon-phone/push. The inventory records why each direct crate is used, the
approved licenses and sources, and the external crate limits of the runtime,
Mac gateway, iPhone link, and push server. The package counts and shipped
notices use the same Cargo targets and features. Lower the limits when a
dependency removal lowers the shipped count.

The inventory also records the Rust, zig, and cargo-zigbuild versions used for
a Mac release. The Mac toolchain also needs both Linux musl targets under the
recorded Rust version. GitHub Actions use full commit IDs and Linux images
use a registry digest.

Run `python3 scripts/check_advisories.py` to check the locked versions against
OSV, crates.io withdrawal records, and the four upstream advisory feeds.
GitHub runs the same check every Monday. The Mac and iPhone release drivers
check the commit they will release before dispatching a real release. The
Mac driver also checks the local tool versions. A failed or incomplete lookup
stops that release. A report that needs an exception must be reviewed first,
then recorded in `accepted_advisories` with `id`, `name`, `version`, `reason`,
and `expires` (a UTC date). The scope of an exception is one package version.

## Changing dependencies

Record a new direct dependency's reason and use in the inventory. Check its
transitive packages and licenses on the targets that ship it. If roughly
200 lines of our own will do, implement it here. Use maintained dependencies
for encryption, storage, and language parsing. Keep platform
watching, TOML parsing, the allocator, and YAML decoding behind their
respective modules. The inventory guard checks those import boundaries.
Tree-sitter and its grammars use exact versions to hold parser output
steady. The iroh link and relay use one exact wire-compatible version.
Other Cargo requirements can accept compatible versions. The lockfiles
determine what ships.

Update the three Rust lockfiles together in the monthly dependency pass.
Routine updates use versions available for at least two weeks. Apply a
reachable security fix within a week. Run the affected tests and regenerate
the notices before landing an update.

A successful signed Mac build preserves `dependency-sources.tar.gz` in its
`build/RC<N>/` folder. It identifies the candidate commit and contains the
three Cargo locks and vendored crate sources, the pinned Sparkle source
checkout, the vendored SwiftTerm and ELK files, the integrity-checked elkjs
npm package, the pinned elkjs and Eclipse ELK source trees, and the shipped
notices. When updating elkjs, record the source revisions for both projects
with the shipped version in the inventory. A source capture failure blocks the
candidate and leaves the diagnostic in `dependency-sources.log`.
