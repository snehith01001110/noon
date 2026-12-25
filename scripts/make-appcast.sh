#!/bin/bash
# Writes and verifies Noon's Sparkle appcast for one release (U1).
#
#   scripts/make-appcast.sh --zip <Noon.zip> --version <x.y.z> --notes <notes.md>
#       [--out <folder>] [--ed-key-file <file>] [--info-plist <Info.plist>]
#       [--sparkle-bin <folder>] [--allow-unsigned]
#
# Give it the final, notarized and stapled ZIP. It checks the app inside (bundle
# id, version, feed, signing key, signature and staple), signs the ZIP with
# Noon's EdDSA key (the login keychain's account dev.thenoonlight.atlas, or
# --ed-key-file for testing), writes appcast.xml with the notes embedded, then
# verifies the appcast independently: one item, the version and build, the
# download URL and length, and the Ed25519 signature against SUPublicEDKey.
# It never uploads anything; it prints the upload command.
#
# --allow-unsigned skips the code signature and staple checks; it is for a
# test ZIP only, never a release.
set -euo pipefail

KEY_ACCOUNT=dev.thenoonlight.atlas
BUNDLE_ID=dev.thenoonlight.atlas
RELEASES_REPO=snehith01001110/noon-releases
FEED_URL="https://github.com/${RELEASES_REPO}/releases/latest/download/appcast.xml"
PLACEHOLDER=NOON_SPARKLE_PUBLIC_KEY_PLACEHOLDER
SPARKLE_VERSION=2.11.1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
ED25519="$SCRIPT_DIR/sparkle-ed25519.swift"

fail() { printf 'error: %s\n' "$1" >&2; exit 1; }
usage() { sed -n '4,6p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 64; }

zip="" version="" notes="" out="" key_file="" info_plist="$REPO/Atlas/Info.plist" sparkle_bin="${SPARKLE_BIN_DIR:-}" allow_unsigned=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --zip) zip="${2:-}"; shift 2 ;;
    --version) version="${2:-}"; shift 2 ;;
    --notes) notes="${2:-}"; shift 2 ;;
    --out) out="${2:-}"; shift 2 ;;
    --ed-key-file) key_file="${2:-}"; shift 2 ;;
    --info-plist) info_plist="${2:-}"; shift 2 ;;
    --sparkle-bin) sparkle_bin="${2:-}"; shift 2 ;;
    --allow-unsigned) allow_unsigned=1; shift ;;
    -h|--help) usage ;;
    *) fail "unknown option $1" ;;
  esac
done
[[ -n "$zip" && -n "$version" && -n "$notes" ]] || usage
[[ -f "$zip" ]] || fail "no ZIP at $zip"
[[ -s "$notes" ]] || fail "the release notes $notes are missing or empty"
[[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "the version must look like 0.1.1, not $version"
[[ -z "$key_file" || -f "$key_file" ]] || fail "no key file at $key_file"
command -v xmllint >/dev/null || fail "xmllint is required"
xcrun --find swift >/dev/null 2>&1 || fail "Swift is required to check the Ed25519 signature"
zip="$(cd "$(dirname "$zip")" && pwd)/$(basename "$zip")"
out="${out:-$(dirname "$zip")}"
mkdir -p "$out"

# 1. The signing key Noon checks updates against. While it is the placeholder,
#    the app never starts its updater, and no appcast may be made.
[[ -f "$info_plist" ]] || fail "no Info.plist at $info_plist"
public_key="$(plutil -extract SUPublicEDKey raw -o - "$info_plist" 2>/dev/null)" \
  || fail "$info_plist has no SUPublicEDKey"
[[ "$public_key" != "$PLACEHOLDER" ]] \
  || fail "$info_plist still holds $PLACEHOLDER: create Noon's key (docs/RELEASE_PACKAGING.md, Updates), put its public key in Atlas/Info.plist and rebuild"
[[ "$(printf '%s' "$public_key" | base64 -D 2>/dev/null | wc -c | tr -d ' ')" == 32 ]] \
  || fail "SUPublicEDKey in $info_plist isn't a 32-byte base64 Ed25519 key"
plist_feed="$(plutil -extract SUFeedURL raw -o - "$info_plist" 2>/dev/null || true)"
[[ "$plist_feed" == "$FEED_URL" ]] || fail "SUFeedURL in $info_plist is '$plist_feed', expected $FEED_URL"

# 2. Sparkle's tools, from the resolved package (any build's derived data).
if [[ -z "$sparkle_bin" ]]; then
  for candidate in "$REPO"/build/*/SourcePackages/artifacts/sparkle/Sparkle/bin \
                   "$REPO"/build/*/*/SourcePackages/artifacts/sparkle/Sparkle/bin \
                   "$HOME"/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin; do
    [[ -x "$candidate/generate_appcast" ]] || continue
    [[ "$(head -1 "$candidate/../CHANGELOG" 2>/dev/null)" == "# $SPARKLE_VERSION" ]] || continue
    sparkle_bin="$candidate"; break
  done
fi
[[ -n "$sparkle_bin" && -x "$sparkle_bin/generate_appcast" && -x "$sparkle_bin/generate_keys" ]] \
  || fail "Sparkle $SPARKLE_VERSION's tools weren't found; build Noon once (it resolves the package) or pass --sparkle-bin"
[[ "$(head -1 "$sparkle_bin/../CHANGELOG" 2>/dev/null)" == "# $SPARKLE_VERSION" ]] \
  || fail "$sparkle_bin isn't Sparkle $SPARKLE_VERSION"

# 3. The private key matches SUPublicEDKey.
if [[ -n "$key_file" ]]; then
  signing_public_key="$(xcrun swift "$ED25519" public-key "$key_file")" || fail "can't read the key file"
  key_source="the key file $key_file"
else
  signing_public_key="$("$sparkle_bin/generate_keys" --account "$KEY_ACCOUNT" -p 2>/dev/null)" \
    || fail "no Sparkle key for account $KEY_ACCOUNT in the login keychain (docs/RELEASE_PACKAGING.md, Updates)"
  key_source="the keychain account $KEY_ACCOUNT"
fi
[[ "$signing_public_key" == "$public_key" ]] \
  || fail "the public key of $key_source ($signing_public_key) isn't SUPublicEDKey ($public_key)"

work="$(mktemp -d "${TMPDIR:-/tmp}/noon-appcast.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# 4. The app in the ZIP: the right bundle, version, feed and key, and (for a
#    release) a valid, stapled Developer ID signature.
mkdir "$work/extract"
ditto -x -k "$zip" "$work/extract" || fail "can't extract $zip"
app="$work/extract/Noon.app"
[[ -d "$app" ]] || fail "$zip doesn't hold Noon.app at its top level"
info="$app/Contents/Info.plist"
read_key() { plutil -extract "$1" raw -o - "$info" 2>/dev/null || true; }
[[ "$(read_key CFBundleIdentifier)" == "$BUNDLE_ID" ]] || fail "the app's bundle id is '$(read_key CFBundleIdentifier)', expected $BUNDLE_ID"
[[ "$(read_key CFBundleShortVersionString)" == "$version" ]] \
  || fail "the app's version is '$(read_key CFBundleShortVersionString)', expected $version"
build="$(read_key CFBundleVersion)"
[[ "$build" =~ ^[0-9]+$ ]] || fail "the app's build number (CFBundleVersion) is '$build'"
[[ "$(read_key SUPublicEDKey)" == "$public_key" ]] \
  || fail "the app's SUPublicEDKey isn't the one in $info_plist; rebuild from this source"
[[ "$(read_key SUFeedURL)" == "$FEED_URL" ]] || fail "the app's SUFeedURL is '$(read_key SUFeedURL)'"
[[ -d "$app/Contents/Frameworks/Sparkle.framework" ]] || fail "the app doesn't embed Sparkle.framework"
minimum_os="$(read_key LSMinimumSystemVersion)"
if [[ "$allow_unsigned" == 0 ]]; then
  codesign --verify --deep --strict "$app" || fail "the app's code signature doesn't verify"
  # Read codesign's whole output first: under pipefail, grep -q exiting at its
  # first match can end codesign with SIGPIPE and fail a correctly signed app.
  signing="$(codesign -dvv "$app" 2>&1)" || fail "the app's signature can't be read"
  grep -q '^Authority=Developer ID Application:' <<<"$signing" || fail "the app isn't signed with Developer ID"
  xcrun stapler validate "$app" >/dev/null || fail "the app has no notarization ticket stapled (notarize, staple, then zip again)"
else
  echo "warning: --allow-unsigned: code signature and staple not checked (test ZIPs only)" >&2
fi

# 5. Generate from a folder holding only this release: one item, and the
#    notes (named after the archive) embedded rather than a second download.
archive_name="$(basename "$zip")"
download_prefix="https://github.com/${RELEASES_REPO}/releases/download/v${version}/"
mkdir "$work/stage"
cp "$zip" "$work/stage/$archive_name"
cp "$notes" "$work/stage/${archive_name%.*}.md"
generate=("$sparkle_bin/generate_appcast" --download-url-prefix "$download_prefix" --embed-release-notes)
if [[ -n "$key_file" ]]; then generate+=(--ed-key-file "$key_file"); else generate+=(--account "$KEY_ACCOUNT"); fi
"${generate[@]}" "$work/stage" || fail "generate_appcast failed"
appcast="$work/stage/appcast.xml"
[[ -f "$appcast" ]] || fail "generate_appcast wrote no appcast.xml"

# 6. Don't trust generate_appcast's exit status: check what it wrote.
xmllint --noout "$appcast" || fail "appcast.xml isn't well-formed"
x() { xmllint --xpath "string($1)" "$appcast"; }
item="(//*[local-name()='item'])[1]"
[[ "$(x "count(//*[local-name()='item'])")" == 1 ]] || fail "the appcast should hold exactly one item"
[[ "$(x "$item/*[local-name()='shortVersionString']")" == "$version" ]] || fail "the appcast's version isn't $version"
[[ "$(x "$item/*[local-name()='version']")" == "$build" ]] || fail "the appcast's build isn't $build"
url="$(x "$item/*[local-name()='enclosure']/@url")"
[[ "$url" == "${download_prefix}${archive_name}" ]] || fail "the appcast's download URL is $url"
length="$(x "$item/*[local-name()='enclosure']/@length")"
[[ "$length" == "$(stat -f %z "$zip")" ]] || fail "the appcast's length $length isn't the ZIP's size"
if [[ -n "$minimum_os" ]]; then
  [[ "$(x "$item/*[local-name()='minimumSystemVersion']")" == "$minimum_os" ]] \
    || fail "the appcast's minimum macOS isn't the app's $minimum_os"
fi
[[ -n "$(x "$item/*[local-name()='description']" | tr -d '[:space:]')" ]] || fail "the appcast has no release notes"
signature="$(x "$item/*[local-name()='enclosure']/@*[local-name()='edSignature']")"
[[ -n "$signature" ]] || fail "the appcast has no EdDSA signature (did the key match the app's SUPublicEDKey?)"
xcrun swift "$ED25519" verify "$public_key" "$signature" "$zip" \
  || fail "the appcast's signature doesn't verify against SUPublicEDKey"

cp "$appcast" "$out/appcast.xml"
echo "Verified appcast for Noon $version (build $build): $length bytes, signed with $key_source."
echo "Wrote $out/appcast.xml"
echo "Upload both to the release's tag v$version (only on the user's instruction to publish):"
echo "  gh release upload v$version \"$zip\" \"$out/appcast.xml\" --repo $RELEASES_REPO"
