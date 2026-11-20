#!/bin/bash
# What a full regression's result depends on besides the source: the tools and the
# system it ran with. scripts/verify.sh records it with a passing `full` run, and
# scripts/release/verify-run.sh reuses that run only when the candidate's tree and
# this fingerprint are both identical.
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
echo "macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion)) $(uname -m)"
xcodebuild -version 2>&1 | tr '\n' ' '; echo
swiftc --version 2>&1 | head -1
rustc --version 2>&1
cargo --version 2>&1
git --version 2>&1
python3 --version 2>&1
command -v cargo-zigbuild >/dev/null 2>&1 && cargo-zigbuild --version 2>&1 | head -1
command -v zig >/dev/null 2>&1 && echo "zig $(zig version 2>&1)"
true
