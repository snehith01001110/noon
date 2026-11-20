# Sourced by the app tier's Swift harnesses (scripts/test_*.sh, measure_*.sh,
# render_map.sh): AtlasCore and SwiftTerm compiled once per source, flags and
# compiler, then copied into each harness's own folder. Each harness compiled
# AtlasCore itself (26 s, or 86 s with -O, on one core), 28 times a run: about
# 15 of the app tier's 28 minutes (RC17's regression, November 19).
#
#   harness_module DIR AtlasCore|SwiftTerm [swiftc flags...]
#
# leaves <Module>.swiftmodule (with its doc and source info) and
# lib<Module>.dylib in DIR, as `swiftc -emit-library -emit-module -module-name
# <Module> <sources> -emit-module-path DIR/... -o DIR/lib<Module>.dylib <flags>`
# would. The library's install name is @rpath/lib<Module>.dylib, so each
# harness's `-rpath DIR` finds its own copy. Built modules are kept in
# $ATLAS_HARNESS_MODULES (default build/harness-modules/), one folder per key
# (a hash of the flags, the compiler, the SDK and each source's name and
# hash); a key never changes meaning, so concurrent harnesses can share it.
# ATLAS_HARNESS_MODULES=off compiles into DIR each time, as before.

harness_module() {
  local dest=$1 module=$2
  shift 2
  local root
  root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  local sources=() file
  case "$module" in
    AtlasCore) for file in "$root"/Core/Sources/AtlasCore/*.swift; do sources+=("${file#"$root"/}"); done ;;
    SwiftTerm)
      while IFS= read -r file; do sources+=("$file"); done < <(cd "$root" &&
        find Terminal/vendor/SwiftTerm/Sources/SwiftTerm -name '*.swift' -not -path '*/iOS/*' | LC_ALL=C sort)
      ;;
    *) echo "harness_module: unknown module $module" >&2; return 2 ;;
  esac
  local compile=(swiftc "$@" -parse-as-library -emit-library -emit-module -module-name "$module")
  if [ "${ATLAS_HARNESS_MODULES:-}" = off ]; then
    (cd "$root" && "${compile[@]}" "${sources[@]}" -emit-module-path "$dest/$module.swiftmodule" \
      -o "$dest/lib$module.dylib")
    return
  fi
  local key
  key=$( {
    printf '%s\n' "${compile[@]}" "${sources[@]}"
    swiftc --version 2>&1
    xcrun --show-sdk-path 2>&1
    xcrun --show-sdk-build-version 2>&1
    (cd "$root" && shasum -a 256 "${sources[@]}")
  } | shasum -a 256 | cut -c1-20)
  local store="${ATLAS_HARNESS_MODULES:-$root/build/harness-modules}"
  local entry="$store/$module-$key"
  if [ ! -f "$entry/lib$module.dylib" ]; then
    mkdir -p "$store"
    local work
    work=$(mktemp -d "$store/.$module-$key.XXXXXX")
    if ! (cd "$root" && "${compile[@]}" "${sources[@]}" -emit-module-path "$work/$module.swiftmodule" \
      -Xlinker -install_name -Xlinker "@rpath/lib$module.dylib" -o "$work/lib$module.dylib"); then
      rm -rf "$work"
      return 1
    fi
    # rename(2) refuses a folder another harness finished first; theirs is the same build.
    python3 -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$work" "$entry" 2>/dev/null || rm -rf "$work"
    # Keep the newest six builds of each module.
    ls -dt "$store/$module"-* 2>/dev/null | tail -n +7 | while IFS= read -r old; do rm -rf "$old"; done
  fi
  cp "$entry/lib$module.dylib" "$entry/$module".* "$dest"/
  touch "$entry"
}
