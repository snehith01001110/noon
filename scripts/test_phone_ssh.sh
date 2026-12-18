#!/bin/bash
# PH4: Noon for iPhone's whole path on this Mac, over real SSH. Builds the command-line
# phone (noon-phone/NoonPhoneKit's noon-phone-probe), then runs Core's PhoneSSHTests and the
# kit's NoonClientTests. Each starts a private sshd on a high loopback port with its own
# host key and authorized_keys in a temporary folder; the user's own SSH files are never
# read or written. Needs only macOS's /usr/sbin/sshd (Remote Login may be off).
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
swift build --package-path noon-phone/NoonPhoneKit --product noon-phone-probe
probe="$(swift build --package-path noon-phone/NoonPhoneKit --show-bin-path)/noon-phone-probe"
NOON_PHONE_PROBE="${probe}" swift test --package-path Core --filter 'PhoneSSHTests'
swift test --package-path noon-phone/NoonPhoneKit
