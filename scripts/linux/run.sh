#!/bin/bash
# The Linux tier (SH0): the runtime as a host runs it. On a Linux machine it
# runs here; on a Mac it runs inside a Debian container (docker, podman or
# Apple's `container`, whichever is installed). `scripts/verify.sh linux`.
#   - the Rust crate: fmt, Clippy (-D warnings), tests, debug build;
#   - the runtime suites in scripts/linux/suites.txt against the debug build;
#   - the static host runtime (x86_64 musl through zig) when cargo-zigbuild is
#     installed, and its `version`.
# Logs in build/Linux/.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"

if [ "$(uname -s)" != Linux ]; then
  engine=""
  for candidate in docker podman container; do
    if command -v "$candidate" >/dev/null 2>&1; then engine="$candidate"; break; fi
  done
  if [ -z "$engine" ]; then
    echo "The Linux tier needs Linux or a container runtime (Docker Desktop, OrbStack, Podman or Apple's container); none is installed. Not run." >&2
    exit 2
  fi
  "$engine" build -t noon-linux -f scripts/linux/Dockerfile scripts/linux
  exec "$engine" run --rm -v "$root:/work" -w /work \
    -e CARGO_TARGET_DIR=/work/build/Linux/target noon-linux scripts/linux/run.sh
fi

toolchain="${ATLAS_RUST_TOOLCHAIN:-1.94.1}"
cargo() { command cargo "+${toolchain}" "$@"; }
logs="${root}/build/Linux"
mkdir -p "$logs"
export ATLAS_TEST_TMPDIR="${ATLAS_TEST_TMPDIR:-${root}/build/test-fixtures-linux}"
mkdir -p "$ATLAS_TEST_TMPDIR"

cargo fmt --manifest-path Runtime/Cargo.toml --all --check
cargo clippy --locked --manifest-path Runtime/Cargo.toml --workspace --all-targets -- -D warnings
cargo test --locked --manifest-path Runtime/Cargo.toml --workspace
cargo build --locked --manifest-path Runtime/Cargo.toml
target="${CARGO_TARGET_DIR:-Runtime/target}"
export ATLAS_RUNTIME="${ATLAS_RUNTIME:-$(cd "$target/debug" && pwd)/atlas-runtime}"

failed=()
while read -r suite reason; do
  case "$suite" in ''|'#'*) continue ;; esac
  echo "== $suite"
  if python3 "scripts/$suite" > "$logs/${suite%.py}.log" 2>&1; then
    echo "   ok"
  else
    echo "   FAILED (log: build/Linux/${suite%.py}.log)"
    failed+=("$suite")
  fi
done < scripts/linux/suites.txt

if command -v cargo-zigbuild >/dev/null 2>&1; then
  cargo zigbuild --locked --profile remote --target x86_64-unknown-linux-musl \
    --manifest-path Runtime/Cargo.toml
  static="$target/x86_64-unknown-linux-musl/remote/atlas-runtime"
  "$static" version
else
  echo "cargo-zigbuild isn't installed: the static host runtime wasn't built."
fi

if [ ${#failed[@]} -gt 0 ]; then
  echo "Linux suites failed: ${failed[*]}" >&2
  exit 1
fi
echo "Linux tier passed."
