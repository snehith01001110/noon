#!/bin/bash
# The iPhone app's terminal view and its stage (PhoneTerminalView.swift, TerminalStage.swift
# in noon-phone/NoonPhone) in an iOS simulator process: what a finger's scrolling sends a
# full-screen agent, that a flick's place is kept, the key bar's Hide Keyboard, and when the
# stage has a size and covers the terminal (scripts/phone-terminal/main.swift).
# No app is launched and nothing is drawn; a simulator it boots has no window and is shut
# down again. NOON_PROBE_SIMULATOR picks one.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
root="$PWD"
udid="${NOON_PROBE_SIMULATOR:-$(xcrun simctl list devices available | sed -nE 's/^ +iPhone [^(]*\(([0-9A-F-]{36})\).*/\1/p' | head -1)}"
[[ -n "${udid}" ]] || { echo "test_phone_terminal: no iPhone simulator is installed" >&2; exit 2; }
package="${root}/build/phone-terminal"
booted=0
cleanup() { if (( booted )); then xcrun simctl shutdown "${udid}" 2>/dev/null || true; fi; }
trap cleanup EXIT
trap 'exit 130' INT TERM

mkdir -p "${package}/Sources/NoonPhoneKit" "${package}/Sources/phone-terminal"
kit="${root}/noon-phone/NoonPhoneKit/Sources/NoonPhoneKit"
ln -sf "${kit}/WheelScroll.swift" "${kit}/TerminalFit.swift" "${package}/Sources/NoonPhoneKit/"
ln -sf "${root}/noon-phone/NoonPhone/PhoneTerminalView.swift" "${root}/noon-phone/NoonPhone/TerminalStage.swift" "${root}/scripts/phone-terminal/main.swift" "${package}/Sources/phone-terminal/"
cat > "${package}/Package.swift" <<'SWIFT'
// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "phone-terminal", platforms: [.iOS(.v17)],
    dependencies: [.package(path: "../../Terminal/vendor/SwiftTerm")],
    targets: [
        .target(name: "NoonPhoneKit"),
        .executableTarget(name: "phone-terminal", dependencies: ["NoonPhoneKit", "SwiftTerm"]),
    ]
)
SWIFT
build=(swift build --package-path "${package}" --triple arm64-apple-ios17.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)")
"${build[@]}"
program="$("${build[@]}" --show-bin-path)/phone-terminal"
if ! xcrun simctl list devices booted | grep -q "${udid}"; then
    xcrun simctl boot "${udid}"
    booted=1
fi
xcrun simctl bootstatus "${udid}" -b > /dev/null
xcrun simctl spawn "${udid}" "${program}"
