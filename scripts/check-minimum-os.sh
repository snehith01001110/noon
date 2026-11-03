#!/bin/bash
# Checks that a built Noon.app runs on the macOS it claims.
#
#   scripts/check-minimum-os.sh <Noon.app> [expected minimum, default 14.0]
#
# Fails unless LSMinimumSystemVersion, and the minimum OS recorded in Noon and
# atlas-runtime (which follow the project's MACOSX_DEPLOYMENT_TARGET), equal the
# expected version, and every other Mach-O file in the bundle (atlas-layout,
# Sparkle's) has an arm64 slice that runs on it. Noon's own executables must be
# arm64 only.
set -euo pipefail

app="${1:?usage: check-minimum-os.sh <Noon.app> [expected minimum]}"
expected="${2:-14.0}"
[[ -d "$app/Contents/MacOS" ]] || { echo "error: not an app bundle: $app" >&2; exit 2; }

failures=0
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

# Compares dotted versions: prints -1, 0 or 1 for a < b, a = b, a > b.
compare() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, x, "."); nb = split(b, y, "."); n = (na > nb) ? na : nb
    for (i = 1; i <= n; i++) { p = x[i] + 0; q = y[i] + 0
      if (p < q) { print -1; exit } if (p > q) { print 1; exit } }
    print 0 }'
}

# The arm64 slice's minimum OS: LC_BUILD_VERSION's minos, or the older
# LC_VERSION_MIN_MACOSX's version.
minimum_of() {
  /usr/bin/vtool -arch arm64 -show-build "$1" 2>/dev/null |
    awk '$1 == "minos" || $1 == "version" { print $2; exit }'
}

plist_minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' \
  "$app/Contents/Info.plist" 2>/dev/null || true)"
if [[ "$plist_minimum" == "$expected" ]]; then
  echo "ok   Info.plist LSMinimumSystemVersion $plist_minimum"
else
  fail "Info.plist LSMinimumSystemVersion is '${plist_minimum:-missing}', expected $expected"
fi

own=(Noon atlas-runtime atlas-layout)
for exe in "${own[@]}"; do
  [[ -f "$app/Contents/MacOS/$exe" ]] || fail "Contents/MacOS/$exe is missing"
done

checked=0
while IFS= read -r -d '' file; do
  /usr/bin/file -b "$file" | grep -q '^Mach-O' || continue
  relative="${file#"$app"/}"
  checked=$((checked + 1))
  archs="$(/usr/bin/lipo -archs "$file" 2>/dev/null || true)"
  minimum="$(minimum_of "$file")"
  case "$relative" in
    Contents/MacOS/Noon | Contents/MacOS/atlas-runtime) rule=equal; own_exe=1 ;;
    Contents/MacOS/atlas-layout) rule=at_most; own_exe=1 ;;
    *) rule=at_most; own_exe=0 ;;
  esac
  if [[ "$own_exe" == 1 && "$archs" != arm64 ]]; then
    fail "$relative is '$archs', expected arm64 only"
  elif [[ " $archs " != *" arm64 "* ]]; then
    fail "$relative has no arm64 slice ($archs)"
  elif [[ -z "$minimum" ]]; then
    fail "$relative records no minimum OS"
  else
    order="$(compare "$minimum" "$expected")"
    if [[ "$rule" == equal && "$order" != 0 ]]; then
      fail "$relative minimum $minimum, expected $expected"
    elif [[ "$rule" == at_most && "$order" == 1 ]]; then
      fail "$relative minimum $minimum is newer than $expected"
    else
      echo "ok   $relative minimum $minimum ($archs)"
    fi
  fi
done < <(find "$app" -type f -perm -u+x -print0)

[[ "$checked" -gt 0 ]] || fail "no Mach-O files found"
if [[ "$failures" -gt 0 ]]; then
  echo "$failures problem(s): $app doesn't run on macOS $expected"
  exit 1
fi
echo "PASS $app runs on macOS $expected or later ($checked Mach-O files)"
