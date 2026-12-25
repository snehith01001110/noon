#!/bin/bash
# Exercises scripts/make-appcast.sh end to end on a dummy Noon.app ZIP (U1),
# with a throwaway Ed25519 key FILE and a throwaway Info.plist holding its
# public key. Never touches the keychain: every signing run passes
# --ed-key-file, and the placeholder case stops before any key lookup.
#   scripts/test_make_appcast.sh [--sparkle-bin <folder>]
set -uo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"
ED25519="$REPO/scripts/sparkle-ed25519.swift"
sparkle_args=()
if [[ "${1:-}" == --sparkle-bin ]]; then sparkle_args=(--sparkle-bin "$2"); fi
root="$(mktemp -d "${ATLAS_TEST_TMPDIR:-${TMPDIR:-/tmp}}/noon-appcast-test.XXXXXX")"
echo "test folder: $root"
failures=0
pass() { echo "PASS: $1"; }
bad() { echo "FAIL: $1"; failures=$((failures + 1)); }

# Find Sparkle's framework next to its tools, as make-appcast.sh finds them.
bin=""
if [[ ${#sparkle_args[@]} -gt 0 ]]; then bin="${sparkle_args[1]}"; else
  for candidate in "$REPO"/build/*/SourcePackages/artifacts/sparkle/Sparkle/bin "$REPO"/build/*/*/SourcePackages/artifacts/sparkle/Sparkle/bin \
                   "$HOME"/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin; do
    [[ -x "$candidate/generate_appcast" && "$(head -1 "$candidate/../CHANGELOG" 2>/dev/null)" == "# 2.11.1" ]] && { bin="$candidate"; break; }
  done
fi
[[ -n "$bin" ]] || { echo "FAIL: Sparkle 2.11.1's tools weren't found; build Noon once"; exit 1; }
framework="$bin/../Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"

public_key="$(xcrun swift "$ED25519" new-test-key "$root/test-ed25519.key")" || { echo "FAIL: no test key"; exit 1; }
other_key="$(xcrun swift "$ED25519" new-test-key "$root/other-ed25519.key")" || exit 1
feed=https://github.com/snehith01001110/noon-releases/releases/latest/download/appcast.xml

make_plist() { # <path> <public key>
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>SUFeedURL</key><string>$feed</string>
<key>SUPublicEDKey</key><string>$2</string>
<key>SUEnableAutomaticChecks</key><true/>
</dict></plist>
PLIST
}
make_zip() { # <zip> <version> <build> <public key>
  local app="$root/app-$2-$3/Noon.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
  printf '#!/bin/sh\nexit 0\n' > "$app/Contents/MacOS/Noon"; chmod +x "$app/Contents/MacOS/Noon"
  cp -R "$framework" "$app/Contents/Frameworks/"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.thenoonlight.atlas</string>
<key>CFBundleName</key><string>Noon</string>
<key>CFBundleExecutable</key><string>Noon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$2</string>
<key>CFBundleVersion</key><string>$3</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>SUFeedURL</key><string>$feed</string>
<key>SUPublicEDKey</key><string>$4</string>
</dict></plist>
PLIST
  (cd "$(dirname "$app")" && ditto -c -k --norsrc --keepParent Noon.app "$1")
}

make_plist "$root/Info.plist" "$public_key"
make_plist "$root/Placeholder-Info.plist" NOON_SPARKLE_PUBLIC_KEY_PLACEHOLDER
mkdir -p "$root/release"
make_zip "$root/release/Noon.zip" 0.1.1 2 "$public_key"
printf '# Noon 0.1.1\n\n- A test release made by scripts/test_make_appcast.sh.\n' > "$root/notes.md"

run() { # <log name> <args...>
  local log="$root/$1.log"; shift
  "$REPO/scripts/make-appcast.sh" ${sparkle_args[@]+"${sparkle_args[@]}"} "$@" > "$log" 2>&1
}

# 1. The repository's own Info.plist (the placeholder) is refused.
if run placeholder --zip "$root/release/Noon.zip" --version 0.1.1 --notes "$root/notes.md" \
     --info-plist "$root/Placeholder-Info.plist" --ed-key-file "$root/test-ed25519.key" --allow-unsigned --out "$root/out-placeholder"; then
  bad "the placeholder key was accepted"
elif grep -q NOON_SPARKLE_PUBLIC_KEY_PLACEHOLDER "$root/placeholder.log"; then pass "the placeholder key is refused"
else bad "the placeholder refusal didn't name it"; cat "$root/placeholder.log"; fi
if grep -q '<string>NOON_SPARKLE_PUBLIC_KEY_PLACEHOLDER</string>' "$REPO/Atlas/Info.plist"; then
  if run repo-placeholder --zip "$root/release/Noon.zip" --version 0.1.1 --notes "$root/notes.md" \
       --ed-key-file "$root/test-ed25519.key" --allow-unsigned --out "$root/out-repo"; then
    bad "the repository's placeholder Info.plist was accepted"
  else pass "the repository's Info.plist (placeholder) is refused"; fi
fi

# 2. A good run writes a signed appcast that verifies.
if run good --zip "$root/release/Noon.zip" --version 0.1.1 --notes "$root/notes.md" \
     --info-plist "$root/Info.plist" --ed-key-file "$root/test-ed25519.key" --allow-unsigned --out "$root/out"; then
  pass "a signed appcast is written and verified"
  sig="$(xmllint --xpath "string(//*[local-name()='enclosure']/@*[local-name()='edSignature'])" "$root/out/appcast.xml")"
  url="$(xmllint --xpath "string(//*[local-name()='enclosure']/@url)" "$root/out/appcast.xml")"
  [[ "$url" == https://github.com/snehith01001110/noon-releases/releases/download/v0.1.1/Noon.zip ]] \
    && pass "download URL $url" || bad "download URL $url"
  xcrun swift "$ED25519" verify "$public_key" "$sig" "$root/release/Noon.zip" 2>/dev/null \
    && pass "the signature verifies on its own" || bad "the signature doesn't verify on its own"
  cp "$root/release/Noon.zip" "$root/tampered.zip"; printf 'x' >> "$root/tampered.zip"
  xcrun swift "$ED25519" verify "$public_key" "$sig" "$root/tampered.zip" 2>/dev/null \
    && bad "a changed ZIP verified" || pass "a changed ZIP doesn't verify"
  xcrun swift "$ED25519" verify "$other_key" "$sig" "$root/release/Noon.zip" 2>/dev/null \
    && bad "another key verified" || pass "another public key doesn't verify"
else bad "the good run failed"; cat "$root/good.log"; fi

# 3. Refusals: a key that isn't SUPublicEDKey, the wrong version, an app
#    holding another key, an unsigned app without --allow-unsigned.
if run wrong-key --zip "$root/release/Noon.zip" --version 0.1.1 --notes "$root/notes.md" \
     --info-plist "$root/Info.plist" --ed-key-file "$root/other-ed25519.key" --allow-unsigned --out "$root/out-wrong-key"; then
  bad "a key file that isn't SUPublicEDKey was accepted"; else pass "a key file that isn't SUPublicEDKey is refused"; fi
if run wrong-version --zip "$root/release/Noon.zip" --version 0.1.2 --notes "$root/notes.md" \
     --info-plist "$root/Info.plist" --ed-key-file "$root/test-ed25519.key" --allow-unsigned --out "$root/out-wrong-version"; then
  bad "a version mismatch was accepted"; else pass "a version mismatch is refused"; fi
mkdir -p "$root/other"; make_zip "$root/other/Noon.zip" 0.1.1 3 "$other_key"
if run app-key --zip "$root/other/Noon.zip" --version 0.1.1 --notes "$root/notes.md" \
     --info-plist "$root/Info.plist" --ed-key-file "$root/test-ed25519.key" --allow-unsigned --out "$root/out-app-key"; then
  bad "an app holding another key was accepted"; else pass "an app holding another key is refused"; fi
if run unsigned --zip "$root/release/Noon.zip" --version 0.1.1 --notes "$root/notes.md" \
     --info-plist "$root/Info.plist" --ed-key-file "$root/test-ed25519.key" --out "$root/out-unsigned"; then
  bad "an unsigned, unstapled app was accepted for release"; else pass "an unsigned, unstapled app is refused for release"; fi

echo "logs and appcast: $root"
[[ $failures == 0 ]] && echo "make-appcast: all checks passed" || echo "make-appcast: $failures failed"
exit $((failures > 0))
