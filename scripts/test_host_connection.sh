#!/bin/bash
# SH3: native Core + SwiftTerm's real PTY, OpenSSH and a private Linux host.
# No application launch, real host, real agent or real user data.
set -euo pipefail
cd "$(dirname "$0")/.."
if ! command -v container >/dev/null && ! command -v docker >/dev/null && ! command -v podman >/dev/null; then
  echo 'The SSH harness needs Docker, Podman or Apple container. Not run.' >&2; exit 2
fi
if [[ ! -f "${ATLAS_REMOTE_DIR:-build/remote}/manifest.json" ]]; then
  echo 'The SSH harness needs ATLAS_REMOTE_DIR pointing to built Linux helpers. Not run.' >&2; exit 2
fi
task_directory=$(mktemp -d "${TMPDIR:-/tmp}/atlas-sh3-harness.XXXXXX")
trap 'rm -rf "$task_directory"' EXIT
swiftc -swift-version 6 -parse-as-library -emit-library -emit-module -module-name AtlasCore \
    Core/Sources/AtlasCore/*.swift -emit-module-path "$task_directory/AtlasCore.swiftmodule" -o "$task_directory/libAtlasCore.dylib"
swiftc -enforce-exclusivity=unchecked -swift-version 5 -parse-as-library -emit-library -emit-module -module-name SwiftTerm \
    $(find Terminal/vendor/SwiftTerm/Sources/SwiftTerm -name '*.swift' -not -path '*/iOS/*') \
    -emit-module-path "$task_directory/SwiftTerm.swiftmodule" -o "$task_directory/libSwiftTerm.dylib"
swiftc -swift-version 6 -parse-as-library -I "$task_directory" -L "$task_directory" -lAtlasCore -lSwiftTerm \
    -Xlinker -rpath -Xlinker "$task_directory" Terminal/Sources/AtlasTerminal/SSHAuthenticationTransport.swift \
    "${ATLAS_HOST_HARNESS_SOURCE:-scripts/test_host_connection.swift}" -o "$task_directory/host-connection"
python3 "${ATLAS_HOST_HARNESS_WRAPPER:-scripts/test_host_connection.py}" "$task_directory/host-connection" "$@"
