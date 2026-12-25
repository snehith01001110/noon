#!/bin/bash
# PH8, PH9: Noon for iPhone's whole path on this Mac, over NoonLink. Builds
# noon-phone-gateway, noon-link's phone stand-in (examples/phone_pair.rs), NoonLink's
# XCFramework and the command-line phone (NoonPhoneKit's noon-phone-probe), starts two
# pairs of relays on 127.0.0.1 sharing one certificate (examples/local_relay.rs), then runs:
# - Core's PhoneLinkEndToEndTests: PhoneLinkController pairs a phone through the real
#   gateway, it reconnects, Noon restarts, the relay changes, the phone is removed;
# - Core's PhoneProbeTests: the probe pairs, lists tasks, opens a terminal and types
#   through PhoneRelay, is refused when removed or with a spent code, takes a new relay;
# - NoonPhoneKit's tests: NoonClient pairs, follows a new relay, says why it can't connect.
# With --interruptions (PH13; the app tier), it runs instead the longer checks of what
# interrupts the path, a minute or two each:
# - Core's PhoneInterruptionTests: two phones on one task hold its size until both
#   leave; a phone gone quiet is let go and its hold given back, one that pings kept;
# - NoonPhoneKit's NoonClientInterruptionTests (each with a relay of its own that stops
#   and starts again): a relay restart, a gateway restart, the path moving from the
#   relay to direct, a phone with no direct path staying on the relay, a Mac gone quiet.
# With --soak [seconds] (PH24; 240 by default, 3600 for a release), Core's PhoneSoakTests:
# ten phones at once, each the app's own client, through one thing after another going
# wrong. Its report is printed; NOON_PHONE_SOAK_SEED repeats a run.
# Nothing touches the internet or the user's own data (each test has its own folder).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
interruptions=0
soak=""
case "${1:-}" in
    --interruptions) interruptions=1 ;;
    --soak)
        soak="${2:-240}"
        [[ "${soak}" =~ ^[1-9][0-9]*$ ]] || { echo "--soak takes a number of seconds" >&2; exit 2; } ;;
    "") ;;
    *) echo "usage: scripts/test_phone_link.sh [--interruptions | --soak [seconds]]" >&2; exit 2 ;;
esac
manifest=noon-phone/link/Cargo.toml
cargo build --locked --manifest-path "${manifest}" --bin noon-phone-gateway --example phone_pair --example local_relay --example bad_link
bash scripts/build-noon-link-xcframework.sh
swift build --package-path noon-phone/NoonPhoneKit --product noon-phone-probe
probe="$(swift build --package-path noon-phone/NoonPhoneKit --show-bin-path)/noon-phone-probe"
bin="$(cd noon-phone/link && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')/debug"

tmp="$(mktemp -d -t noon-phone-link)"
relay_pid=""
cleanup() {
    exec 3>&- 2>/dev/null || true
    if [[ -n "${relay_pid}" ]]; then
        for _ in $(seq 50); do kill -0 "${relay_pid}" 2>/dev/null || break; sleep 0.1; done
        kill "${relay_pid}" 2>/dev/null || true
    fi
    rm -rf "${tmp}" "/tmp/noon-soak-$$"
}
trap cleanup EXIT
mkfifo "${tmp}/in"
"${bin}/examples/local_relay" "${tmp}/root.der" 4 < "${tmp}/in" > "${tmp}/relays.json" &
relay_pid=$!
exec 3> "${tmp}/in"
for _ in $(seq 300); do [[ -s "${tmp}/relays.json" ]] && break; sleep 0.1; done
relays="$(python3 -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))["relays"][:2]))' "${tmp}/relays.json")"
new_relays="$(python3 -c 'import json,sys; print(",".join(json.load(open(sys.argv[1]))["relays"][2:]))' "${tmp}/relays.json")"
[[ -n "${relays}" ]] || { echo "the relays didn't start" >&2; exit 1; }

export NOON_PHONE_GATEWAY="${bin}/noon-phone-gateway" NOON_PHONE_PAIR="${bin}/examples/phone_pair" \
    NOON_PHONE_PROBE="${probe}" NOON_RELAYS="${relays}" NOON_RELAY_ROOT="${tmp}/root.der" \
    NOON_LOCAL_RELAY="${bin}/examples/local_relay" NOON_BAD_LINK="${bin}/examples/bad_link" \
    NOON_REPLACEMENT_RELAYS="${new_relays}"
if [[ -n "${soak}" ]]; then
    export NOON_PHONE_SOAK="${soak}" NOON_PHONE_SOAK_FOLDER="/tmp/noon-soak-$$"
    swift test --package-path Core --no-parallel --filter PhoneSoakTests
    exit
fi
if (( interruptions )); then
    export NOON_PHONE_INTERRUPTIONS=1
    core=(--filter PhoneInterruptionTests) kit=(--filter NoonClientInterruptionTests)
else
    core=(--filter 'PhoneLinkEndToEndTests|PhoneProbeTests|PhoneSlowNetworkTests') kit=(--skip NoonClientInterruptionTests)
fi
# The two packages at once, a few tests of each at a time: each test has its own folder and
# gateway, and mostly waits. The interruption checks time what they interrupt: one by one.
at_once=(--parallel --num-workers 3)
(( interruptions )) && at_once=(--no-parallel)
swift test --package-path Core "${at_once[@]}" "${core[@]}" > "${tmp}/core.log" 2>&1 &
core_pid=$!
kit_status=0
swift test --package-path noon-phone/NoonPhoneKit "${at_once[@]}" "${kit[@]}" || kit_status=$?
core_status=0
wait "${core_pid}" || core_status=$?
cat "${tmp}/core.log"
(( core_status == 0 && kit_status == 0 )) || { echo "test_phone_link: Core exit ${core_status}, NoonPhoneKit exit ${kit_status}" >&2; exit 1; }
