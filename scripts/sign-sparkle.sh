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
