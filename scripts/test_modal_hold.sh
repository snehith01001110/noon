#!/bin/bash
# OG5: the proof behind AlertSheet (scripts/test_modal_hold.swift): a run loop nested
# inside a main-queue block holds the main queue; one nested from a run-loop callout
# doesn't. No window is shown.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/atlas-modal-hold.XXXXXX")
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 5 -O scripts/test_modal_hold.swift -o "$work/proof" 2>/dev/null
out=$("$work/proof")
echo "$out"
grep -qx 'timer callout, kCFRunLoopDefaultMode: queued main block ran: true' <<<"$out"
grep -qx 'main-queue block, kCFRunLoopDefaultMode: queued main block ran: false' <<<"$out"
grep -qx 'main-actor task, kCFRunLoopDefaultMode: queued main block ran: false' <<<"$out"
echo "test_modal_hold: a nested run loop holds the main queue only inside a main-queue job"
