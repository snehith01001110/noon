#!/bin/bash
# SH2: the static Linux runtimes Noon carries for hosts, built with zig
# (`brew install zig` or `pip install ziglang`; `cargo install --locked
# cargo-zigbuild`; `rustup target add x86_64-unknown-linux-musl
# aarch64-unknown-linux-musl`). Writes into OUT (default: the app's
# Resources/remote when run by Xcode, else build/remote):
#   atlas-runtime-linux-x86_64.gz, atlas-runtime-linux-aarch64.gz,
#   manifest.json {build, files: {name: {sha256, size}}}.
# The build id is `<version>-<build number>+<commit>[-dirty.<hash>]`, so a
# changed tree always installs a new helper. Release requires the tools; a
# Debug build without them writes an empty manifest and warns, so Play builds.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
if [[ -n "${TARGET_BUILD_DIR:-}" && -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]]; then
  out="${1:-${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/remote}"
else
  out="${1:-${root}/build/remote}"
fi
mkdir -p "$out"
# Debug (Play) never fails here: any error leaves an empty manifest and a
# warning (review of SH2). Nor does an ad hoc signed Release build (SP0's "Noon
# (Release)" scheme, for measuring speed in Play): only a Release build signed
# with an identity (scripts/release/build.sh's Developer ID) needs the runtimes.
strict=false
if [[ "${CONFIGURATION:-}" == Release && "${CODE_SIGN_IDENTITY:--}" != "-" ]]; then strict=true; fi
if [[ -n "${CONFIGURATION:-}" && "$strict" != true ]]; then
  trap 'echo "warning: Noon'"'"'s host runtimes didn'"'"'t build; this build can'"'"'t connect to SSH hosts." >&2; printf '"'"'{"build":null,"files":{}}\n'"'"' > "$out/manifest.json"; exit 0' ERR
fi

# zig from pip's ziglang when no `zig` is on PATH.
if ! command -v zig >/dev/null 2>&1; then
  zigdir="$(python3 -c 'import ziglang, os; print(os.path.dirname(ziglang.__file__))' 2>/dev/null || true)"
  [[ -n "$zigdir" ]] && export PATH="${zigdir}:${PATH}"
fi
if ! command -v cargo-zigbuild >/dev/null 2>&1 || ! command -v zig >/dev/null 2>&1; then
  if [[ "$strict" == true ]]; then
    echo "error: Noon's host runtimes need zig and cargo-zigbuild (see scripts/build-remote-runtime.sh)." >&2
    exit 1
  fi
  echo "warning: zig or cargo-zigbuild isn't installed; this build can't connect to SSH hosts." >&2
  printf '{"build":null,"files":{}}\n' > "$out/manifest.json"
  exit 0
fi

pbx="${root}/atlas.xcodeproj/project.pbxproj"
version="${MARKETING_VERSION:-$(grep -m1 -o 'MARKETING_VERSION = [^;]*' "$pbx" | sed 's/.* = //')}"
number="${CURRENT_PROJECT_VERSION:-$(grep -m1 -o 'CURRENT_PROJECT_VERSION = [^;]*' "$pbx" | sed 's/.* = //')}"
commit="$(git -C "$root" rev-parse --short=10 HEAD)"
build="${version}-${number}+${commit}"
dirty="$( (git -C "$root" diff HEAD -- Runtime; git -C "$root" ls-files --others --exclude-standard -- Runtime) | shasum -a 256 2>/dev/null || (git -C "$root" diff HEAD -- Runtime; git -C "$root" ls-files --others --exclude-standard -- Runtime) | sha256sum)"
if [[ -n "$(git -C "$root" status --porcelain -- Runtime)" ]]; then
  build="${build}-dirty.${dirty:0:8}"
fi
export NOON_BUILD="$build"

toolchain=()
[[ -n "${ATLAS_RUST_TOOLCHAIN:-}" ]] && toolchain=("+${ATLAS_RUST_TOOLCHAIN}")
# Xcode's macOS settings mustn't reach the Linux C compilers (bundled SQLite,
# the tree-sitter grammars).
unset MACOSX_DEPLOYMENT_TARGET SDKROOT
# Release: small and fully optimized (`remote`); Play's Debug builds the
# quicker `remote-dev`, and a failure there only warns, so Play still runs.
profile=remote
[[ -n "${CONFIGURATION:-}" && "${CONFIGURATION}" != Release ]] && profile=remote-dev
if ! cargo ${toolchain[@]+"${toolchain[@]}"} zigbuild --locked --profile "$profile" \
  --manifest-path "${root}/Runtime/Cargo.toml" \
  --target x86_64-unknown-linux-musl --target aarch64-unknown-linux-musl; then
  if [[ "$profile" == remote ]]; then exit 1; fi
  echo "warning: Noon's host runtimes didn't build; this build can't connect to SSH hosts." >&2
  printf '{"build":null,"files":{}}\n' > "$out/manifest.json"
  exit 0
fi

target="${CARGO_TARGET_DIR:-${root}/Runtime/target}"
python3 - "$out" "$build" "$target" "$profile" <<'EOF'
import gzip, hashlib, json, pathlib, sys
out, build, target, profile = pathlib.Path(sys.argv[1]), sys.argv[2], pathlib.Path(sys.argv[3]), sys.argv[4]
files = {}
for arch in ('x86_64', 'aarch64'):
    binary = (target / f'{arch}-unknown-linux-musl/{profile}/atlas-runtime').read_bytes()
    name = f'atlas-runtime-linux-{arch}.gz'
    # mtime 0: the same binary always gives the same bytes.
    packed = gzip.compress(binary, compresslevel=9, mtime=0)
    (out / name).write_bytes(packed)
    files[name] = {'sha256': hashlib.sha256(packed).hexdigest(), 'size': len(packed)}
    if profile == 'remote' and len(packed) > 12 * 1024 * 1024:
        sys.exit(f'{name} is {len(packed)} bytes, over the 12 MiB budget')
(out / 'manifest.json').write_text(json.dumps({'build': build, 'files': files}, indent=2, sort_keys=True) + '\n')
print(json.dumps({'build': build, 'files': files}, indent=2))
EOF
cp "${root}/scripts/remote/install.sh" "$out/install.sh"
