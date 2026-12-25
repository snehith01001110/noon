#!/bin/bash
# The Linux tier (SH0): the runtime as a host runs it. On a Linux machine it
# runs here as an ordinary user. On a Mac, or with --container, it runs inside
# Debian using Docker, Podman or Apple's container. `scripts/verify.sh linux`.
#   - the Rust crate: fmt, Clippy (-D warnings), tests, debug build;
#   - the runtime suites in scripts/linux/suites.txt against the debug build;
#   - the static host runtime (x86_64 musl through zig) when cargo-zigbuild is
#     installed, and its `version`.
# Logs in build/Linux/.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"

if [ "$(id -u)" = 0 ]; then
  echo "Run the Linux tier from an ordinary account so its read-only fixtures test file permissions." >&2
  exit 2
fi

if [ "$(uname -s)" != Linux ] || [ "${1:-}" = --container ]; then
  engine=""
  for candidate in docker podman container; do
    if command -v "$candidate" >/dev/null 2>&1; then engine="$candidate"; break; fi
  done
  if [ -z "$engine" ]; then
    echo "The Linux tier needs Linux or a container runtime (Docker Desktop, OrbStack, Podman or Apple's container); none is installed. Not run." >&2
    exit 2
  fi
  test_uid=$(id -u)
  test_gid=$(id -g)
  user_namespace=()
  # With rootless Podman the default namespace maps the checkout owner to
  # root. Map that owner to the ordinary user the image runs instead.
  if [ "$engine" = podman ] && [ "$(podman info --format '{{.Host.Security.Rootless}}')" = true ]; then
    user_namespace=("--userns=keep-id:uid=${test_uid},gid=${test_gid}")
  fi
  "$engine" build -t noon-linux -f scripts/linux/Dockerfile \
    --build-arg "NOON_TEST_UID=${test_uid}" --build-arg "NOON_TEST_GID=${test_gid}" scripts/linux
  exec "$engine" run --rm ${user_namespace[@]+"${user_namespace[@]}"} -v "$root:/work" -w /work \
    -e CARGO_TARGET_DIR=/work/build/Linux/target -e ATLAS_TEST_TMPDIR=/tmp/noon-linux-fixtures \
    -e "CARGO_PROFILE_DEV_OPT_LEVEL=${CARGO_PROFILE_DEV_OPT_LEVEL:-0}" \
    -e "CARGO_PROFILE_TEST_OPT_LEVEL=${CARGO_PROFILE_TEST_OPT_LEVEL:-0}" noon-linux scripts/linux/run.sh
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

# The suites several at a time (scripts/run_suites.py), with the options
# scripts/runtime_suites.txt gives them (alone, shards).
suites=$(mktemp)
while read -r suite reason; do
  case "$suite" in ''|'#'*) continue ;; esac
  line=$(grep -E "(^|[:|] *)python3 scripts/${suite}\$" scripts/runtime_suites.txt | head -1 || true)
  echo "${line:-python3 scripts/${suite}}"
done < scripts/linux/suites.txt > "$suites"
failed=()
python3 scripts/run_suites.py --logs "$logs" --times "$logs/suite-times.json" "$suites" || failed+=(suites)
rm -f "$suites"

if command -v cargo-zigbuild >/dev/null 2>&1; then
  cargo zigbuild --locked --profile remote --target x86_64-unknown-linux-musl \
    --manifest-path Runtime/Cargo.toml
  static="$target/x86_64-unknown-linux-musl/remote/atlas-runtime"
  "$static" version
else
  echo "cargo-zigbuild isn't installed: the static host runtime wasn't built."
fi

if [ ${#failed[@]} -gt 0 ]; then
  echo "Linux suites failed (run_suites' FAILED line above; logs in build/Linux/)" >&2
  exit 1
fi
echo "Linux tier passed."
