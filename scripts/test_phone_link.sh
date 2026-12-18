#!/bin/bash
# PH8: pairing v3 end to end on this Mac. Builds noon-phone-gateway and noon-link's
# phone stand-in (examples/phone_pair.rs), starts two relays on 127.0.0.1 sharing one
# certificate (examples/local_relay.rs), then runs Core's PhoneLinkEndToEndTests:
# PhoneLinkController pairs a phone through the real gateway, it reconnects, Noon
# restarts, the relay changes, the phone is removed. Nothing touches the internet or the
# user's own data (each test has its own folder under /tmp).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
manifest=noon-phone/link/Cargo.toml
cargo build --locked --manifest-path "${manifest}" --bin noon-phone-gateway --example phone_pair --example local_relay
bin="$(cd noon-phone/link && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')/debug"

tmp="$(mktemp -d -t noon-phone-link)"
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
mkfifo "${tmp}/in"
"${bin}/examples/local_relay" "${tmp}/root.der" 2 < "${tmp}/in" > "${tmp}/relays.json" &
relay_pid=$!
exec 3> "${tmp}/in"
for _ in $(seq 300); do [[ -s "${tmp}/relays.json" ]] && break; sleep 0.1; done
relays="$(python3 -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))["relays"]))' "${tmp}/relays.json")"
[[ -n "${relays}" ]] || { echo "the relays didn't start" >&2; exit 1; }

NOON_PHONE_GATEWAY="${bin}/noon-phone-gateway" NOON_PHONE_PAIR="${bin}/examples/phone_pair" \
NOON_RELAYS="${relays}" NOON_RELAY_ROOT="${tmp}/root.der" \
    swift test --package-path Core --filter 'PhoneLinkEndToEndTests'
