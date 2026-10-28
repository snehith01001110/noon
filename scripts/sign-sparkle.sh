#!/bin/bash
# Signs Sparkle's nested executables (U1) with the build's identity, the
# hardened runtime and, for a real identity, a secure timestamp, innermost
# first, then the framework, as Sparkle's documentation does for apps signed
# outside Xcode's archive export. Xcode's embed step re-signs only the
# framework itself, so without this Autoupdate, Updater.app and the XPC
# services keep Sparkle's ad hoc signatures and notarization rejects the app.
# Runs as the target's last build phase, after Xcode embedded the framework
# and before it signs the app.
set -euo pipefail
framework="${TARGET_BUILD_DIR}/${FRAMEWORKS_FOLDER_PATH}/Sparkle.framework"
if [[ ! -d "$framework" ]]; then
  echo "error: Sparkle.framework isn't embedded at $framework" >&2
  exit 1
fi
identity="${EXPANDED_CODE_SIGN_IDENTITY:--}"
# A build signed for distribution must carry Noon's real update key: with the
# placeholder the updater never starts, so its users would never be offered
# an update. Debug and ad hoc builds keep the placeholder.
if [[ "$identity" != "-" ]]; then
  plist="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
  key="$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist" 2>/dev/null || true)"
  bytes="$(printf '%s' "$key" | /usr/bin/base64 -D 2>/dev/null | /usr/bin/wc -c | tr -d ' ')"
  if [[ "$bytes" != "32" ]]; then
    echo "error: SUPublicEDKey in $plist isn't a 32-byte Ed25519 public key; create Noon's update key (docs/RELEASE_PACKAGING.md, Updates) before signing for distribution" >&2
    exit 1
  fi
fi
flags=(--force --options runtime --sign "$identity")
# Notarization needs a secure timestamp on every nested executable; an ad hoc
# signature can't carry one.
if [[ "$identity" != "-" ]]; then flags+=(--timestamp); fi
version="$framework/Versions/B"
for xpc in "$version"/XPCServices/*.xpc; do
  case "$(basename "$xpc")" in
    Downloader.xpc) /usr/bin/codesign "${flags[@]}" --preserve-metadata=entitlements "$xpc" ;;
    *) /usr/bin/codesign "${flags[@]}" "$xpc" ;;
  esac
done
/usr/bin/codesign "${flags[@]}" "$version/Autoupdate"
/usr/bin/codesign "${flags[@]}" "$version/Updater.app"
/usr/bin/codesign "${flags[@]}" "$framework"
