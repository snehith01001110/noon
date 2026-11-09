// SH2: the build id (`NOON_BUILD`) that `version` and `hello.build` report;
// the build scripts set it, and a change rebuilds the runtime.
fn main() {
    println!("cargo:rerun-if-env-changed=NOON_BUILD");
}
