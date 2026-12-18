#!/usr/bin/env bash
# PH6: an iOS process dials a Mac process by key. Builds NoonLink for the
# iOS simulator, links examples/ios_probe.c against it, starts
# examples/mac_echo, and runs the probe inside a simulator booted without a
# window (shut down again after). `--public` uses one of n0's public relays (for
# development and testing) instead of a relay on this Mac. Also prints how
# much NoonLink adds to a dead-stripped iOS device executable.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "${here}"
mode="${1:-}"
udid="${NOON_PROBE_SIMULATOR:-$(xcrun simctl list devices available | sed -nE 's/^ +iPhone [^(]*\(([0-9A-F-]{36})\).*/\1/p' | head -1)}"
[ -n "${udid}" ] || { echo "ios_probe: no iPhone simulator is installed" >&2; exit 2; }
out="$(mktemp -d)"
booted=0
mac_pid=
root=
# Every way out (a failure, Ctrl-C, success) shuts down what this started.
cleanup() {
  exec 7>&- 2>/dev/null || true
  if [ -n "${mac_pid}" ]; then kill "${mac_pid}" 2>/dev/null || true; wait "${mac_pid}" 2>/dev/null || true; fi
  if [ "${booted}" = 1 ]; then xcrun simctl shutdown "${udid}" 2>/dev/null || true; fi
  [ -n "${root}" ] && rm -f "${root}"
  rm -rf "${out}"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo build --locked --release --lib --target aarch64-apple-ios-sim --target aarch64-apple-ios
cargo build --locked --release --example mac_echo
frameworks=(-framework Security -framework SystemConfiguration -framework Network -framework CoreFoundation -lresolv)
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -Os -Iinclude examples/ios_probe.c \
  target/aarch64-apple-ios-sim/release/libnoon_link.a "${frameworks[@]}" -Wl,-dead_strip -o "${out}/probe-sim"
xcrun --sdk iphoneos clang -target arm64-apple-ios17.0 -Os -Iinclude examples/ios_probe.c \
  target/aarch64-apple-ios/release/libnoon_link.a "${frameworks[@]}" -Wl,-dead_strip -o "${out}/probe-ios"
echo 'int main(void){return 0;}' > "${out}/empty.c"
xcrun --sdk iphoneos clang -target arm64-apple-ios17.0 -Os "${out}/empty.c" -Wl,-dead_strip -o "${out}/empty-ios"
strip -x "${out}/probe-ios" "${out}/empty-ios"
echo "ios_probe: NoonLink adds $(( ($(stat -f %z "${out}/probe-ios") - $(stat -f %z "${out}/empty-ios")) / 1024 )) KiB to an iOS device executable"

if ! xcrun simctl list devices booted | grep -q "${udid}"; then
  # Ours to shut down only once our boot succeeded (another may have won).
  xcrun simctl boot "${udid}"
  booted=1
fi
xcrun simctl bootstatus "${udid}" -b >/dev/null
mkfifo "${out}/stdin"
target/release/examples/mac_echo ${mode} < "${out}/stdin" > "${out}/mac" 2> "${out}/mac.err" &
mac_pid=$!
exec 7>"${out}/stdin"
for _ in $(seq 150); do [ -s "${out}/mac" ] && break; kill -0 "${mac_pid}" 2>/dev/null || break; sleep 0.2; done
if ! read -r mac_id relay root < "${out}/mac"; then
  echo "ios_probe: the Mac stand-in didn't start: $(cat "${out}/mac.err")" >&2
  exit 1
fi
xcrun simctl spawn "${udid}" "${out}/probe-sim" "${mac_id}" "${relay}" ${root:+"${root}"}
