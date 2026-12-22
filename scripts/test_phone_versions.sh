#!/bin/bash
# PH16: the two apps update separately, so each must work with the other's released
# version. Builds Noon 0.6.0's phone code, gateway and Core from its commit (kept in
# build/phone-versions, so later runs only test) and runs Core's PhoneProbeTests both ways,
# through relays on 127.0.0.1:
# - 0.6.0's phone (noon-phone-probe; the first TestFlight build has the same phone code)
#   with this Mac side;
# - this phone with 0.6.0's Mac side, checked by 0.6.0's own tests.
# Needs that commit in the clone. Nothing touches the internet or the user's own data.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
root="${PWD}"
older=a18ac579  # Noon 0.6.0 (RC26)
git cat-file -e "${older}^{commit}" 2>/dev/null || {
    echo "test_phone_versions: ${older} isn't in this clone (a shallow one?): git fetch --unshallow" >&2; exit 1; }
old="${root}/build/phone-versions/${older}"
if [[ ! -d "${old}/noon-phone" ]]; then
    mkdir -p "${old}.new"
    git archive "${older}" Core noon-phone/link noon-phone/NoonPhoneKit | tar -x -C "${old}.new"
    mv "${old}.new" "${old}"
fi

build_old() {
    export MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_TARGET_DIR="${old}/target"
    cargo build --locked --manifest-path "${old}/noon-phone/link/Cargo.toml" --bin noon-phone-gateway
    local kit="${old}/noon-phone/NoonPhoneKit" headers="${old}/headers"
    if [[ ! -d "${kit}/NoonLinkFFI.xcframework" ]]; then
        cargo build --locked --release --lib --manifest-path "${old}/noon-phone/link/Cargo.toml" --target aarch64-apple-darwin
        mkdir -p "${headers}"
        cp "${old}/noon-phone/link/include/noon_link.h" "${old}/noon-phone/link/include/module.modulemap" "${headers}/"
        xcodebuild -create-xcframework -library "${old}/target/aarch64-apple-darwin/release/libnoon_link.a" \
            -headers "${headers}" -output "${kit}/NoonLinkFFI.xcframework" >/dev/null
    fi
    swift build --package-path "${kit}" --product noon-phone-probe
}
build_new() {
    cargo build --locked --manifest-path noon-phone/link/Cargo.toml --bin noon-phone-gateway --example local_relay
    bash scripts/build-noon-link-xcframework.sh
    swift build --package-path noon-phone/NoonPhoneKit --product noon-phone-probe
}
tmp="$(mktemp -d -t noon-phone-versions)"
relay_pid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    if [[ -n "${relay_pid}" ]]; then
        for _ in $(seq 50); do kill -0 "${relay_pid}" 2>/dev/null || break; sleep 0.1; done
        kill "${relay_pid}" 2>/dev/null || true
    fi
    rm -rf "${tmp}"
}
trap cleanup EXIT
(build_old) > "${tmp}/build-old.log" 2>&1 & old_build=$!
build_new
wait "${old_build}" || { cat "${tmp}/build-old.log"; echo "test_phone_versions: 0.6.0 didn't build" >&2; exit 1; }

new_bin="$(cd noon-phone/link && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')/debug"
new_probe="$(swift build --package-path noon-phone/NoonPhoneKit --show-bin-path)/noon-phone-probe"
old_probe="$(swift build --package-path "${old}/noon-phone/NoonPhoneKit" --show-bin-path)/noon-phone-probe"
mkfifo "${tmp}/in"
"${new_bin}/examples/local_relay" "${tmp}/root.der" 1 < "${tmp}/in" > "${tmp}/relays.json" &
relay_pid=$!
exec 3> "${tmp}/in"
for _ in $(seq 300); do [[ -s "${tmp}/relays.json" ]] && break; sleep 0.1; done
export NOON_RELAY_ROOT="${tmp}/root.der"
NOON_RELAYS="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["relays"][0])' "${tmp}/relays.json")"
export NOON_RELAYS

NOON_PHONE_PROBE="${new_probe}" NOON_PHONE_GATEWAY="${old}/target/debug/noon-phone-gateway" \
    swift test --package-path "${old}/Core" --filter PhoneProbeTests > "${tmp}/old-mac.log" 2>&1 & old_mac=$!
status=0
echo "== 0.6.0's phone with this Mac side"
NOON_PHONE_OLDER_PROBE=1 NOON_PHONE_PROBE="${old_probe}" NOON_PHONE_GATEWAY="${new_bin}/noon-phone-gateway" \
    swift test --package-path Core --filter PhoneProbeTests > "${tmp}/old-phone.log" 2>&1 || status=1
cat "${tmp}/old-phone.log"
echo "== this phone with 0.6.0's Mac side"
wait "${old_mac}" || status=1
cat "${tmp}/old-mac.log"
# A run that skipped its tests, or found none, proves nothing.
for log in old-phone old-mac; do
    grep -Eq "Executed [1-9][0-9]* tests, with 0 failures" "${tmp}/${log}.log" || status=1
done
(( status == 0 )) && echo "test_phone_versions: the phone's and the Mac's protocol work with the other side's 0.6.0" || echo "test_phone_versions: failed" >&2
exit "${status}"
