#!/bin/bash
# The app's signatures, architectures, minimum OS, entitlements, Info.plist,
# Sparkle items, resources and bundled help, into <out>/inspect.txt. Reads only.
source "$(dirname "$0")/common.sh"
need_app
cd "$OUT" || exit 1
A=$REL W=$SOURCE
{
echo "== source"; git -C "$W" rev-parse HEAD
echo "== codesign verify (--deep --strict --all-architectures)"; codesign --verify --deep --strict --all-architectures "$A" 2>&1; echo "exit $?"
for exe in Noon atlas-runtime atlas-layout noon-phone-gateway; do
  echo "== $exe"; lipo -archs "$A/Contents/MacOS/$exe"
  echo "minos $(vtool -show-build "$A/Contents/MacOS/$exe" 2>/dev/null | awk '/minos/ {print $2}')"
  codesign -dvv "$A/Contents/MacOS/$exe" 2>&1 | grep -E "Signature|flags|Authority|Timestamp|TeamIdentifier"
  echo "-- entitlements"; codesign -d --entitlements - --xml "$A/Contents/MacOS/$exe" 2>/dev/null | plutil -p - 2>/dev/null || echo "(none)"
done
echo "== app entitlements"; codesign -d --entitlements - --xml "$A" 2>/dev/null | plutil -p - 2>/dev/null || echo "(none)"
echo "== Info.plist"; plutil -p "$A/Contents/Info.plist" | grep -E "LSMinimumSystemVersion|CFBundleShortVersionString|CFBundleVersion|CFBundleIdentifier"
echo "== Sparkle settings"; plutil -p "$A/Contents/Info.plist" | grep -E '"SU'
K=$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$A/Contents/Info.plist")
[ "$K" = "$(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$W/Atlas/Info.plist")" ] && echo "SUPublicEDKey matches the source ($(printf %s "$K" | base64 -D | wc -c | tr -d ' ') bytes)" || echo "SUPublicEDKey MISMATCH"
SP="$A/Contents/Frameworks/Sparkle.framework"
for item in "$SP/Versions/B/XPCServices/Downloader.xpc" "$SP/Versions/B/XPCServices/Installer.xpc" "$SP/Versions/B/Autoupdate" "$SP/Versions/B/Updater.app" "$SP"; do
  echo "-- ${item#$A/}"; codesign -dvv "$item" 2>&1 | grep -E "Signature|flags|Authority=Developer|Timestamp|TeamIdentifier"
  codesign --verify --strict "$item" 2>&1; echo "verify exit $?"
done
echo "== resources"; ls "$A/Contents/Resources"
echo "== helper rpaths"; otool -l "$A/Contents/MacOS/atlas-layout" | awk '/cmd LC_RPATH/ {getline; getline; print}'
echo "== elk"; ls "$A/Contents/Resources/elk"; shasum -a 256 "$A/Contents/Resources/elk/elk.bundled.js"
echo "== bundled help matches the source"; cmp "$A/Contents/Resources/NOON_HELP.md" "$W/docs/NOON_HELP.md" && echo identical
} > "$OUT/inspect.txt" 2>&1
python3 "$SOURCE/scripts/check_remote_resources.py" "$APP/Contents/Resources/remote" \
  --installer "$SOURCE/scripts/remote/install.sh" > "$OUT/inspect-remote.json" 2>&1
remote_code=$?
printf '\n== Linux host resources (exit %s)\n' "$remote_code" >> "$OUT/inspect.txt"
cat "$OUT/inspect-remote.json" >> "$OUT/inspect.txt"
cat "$OUT/inspect.txt"
exit "$remote_code"
