# Dependency checks

Run `scripts/verify.sh static` for the offline inventory. The first run on a
fresh checkout needs `cargo fetch --locked` for Runtime, noon-phone/link,
and noon-phone/push. The inventory records why each direct crate is used, the
approved licenses and sources, and the external crate limits of the runtime,
Mac gateway, iPhone link, and push server. The package counts and shipped
notices use the same Cargo targets and features. Lower the limits when a
dependency removal lowers the shipped count.

The inventory also records the Rust, zig, and cargo-zigbuild versions used for
a Mac release. GitHub Actions use full commit IDs and the Linux image uses a
registry digest.

Run `python3 scripts/check_advisories.py` to check the locked versions against
OSV, crates.io withdrawal records, and the four upstream advisory feeds.
GitHub runs the same check every Monday. The Mac and iPhone release drivers
check the commit they will release before dispatching a real release. The
Mac driver also checks the local tool versions. A failed or incomplete lookup
stops that release. A report that needs an exception must be reviewed first,
then recorded in `accepted_advisories` with `id`, `name`, `version`, `reason`,
and `expires` (a UTC date). The scope of an exception is one package version.
