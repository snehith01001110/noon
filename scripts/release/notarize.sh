#!/bin/bash
# Notarizes the signed candidate ZIP, staples a copy of the app, and packages the
# final ZIP (<out>/final/Noon.zip), into <out>/notarize.txt. An upload to Apple:
# only on the user's explicit "go".
source "$(dirname "$0")/common.sh"
need_app
cd "$OUT" || exit 1
Z="Noon-$(version)-arm64-signed-$(short).zip"
{
echo "== submit $Z (profile $NOTARY_PROFILE)"
xcrun notarytool submit "$Z" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1 | tee notary-submit.log
ID=$(awk '/^  id: / {print $2; exit}' notary-submit.log)
echo "submission $ID"
xcrun notarytool log "$ID" --keychain-profile "$NOTARY_PROFILE" notary-log.json >/dev/null 2>&1; echo "log fetch exit $?"
grep -q "status: Accepted" notary-submit.log || { echo "NOT ACCEPTED"; exit 1; }
rm -rf final; mkdir final
A=$REL
ditto "$A" final/Noon.app
echo "== staple"; xcrun stapler staple final/Noon.app; echo "exit $?"
xcrun stapler validate final/Noon.app; echo "validate exit $?"
echo "== codesign verify (stapled)"; codesign --verify --deep --strict --all-architectures final/Noon.app; echo "exit $?"
echo "== gatekeeper (stapled)"; spctl -a -vvv -t exec final/Noon.app 2>&1; echo "exit $?"
echo "== only the ticket differs from the signed app"; diff -r "$A" final/Noon.app
(cd final && ditto -c -k --norsrc --keepParent Noon.app Noon.zip)
mkdir final/extract; ditto -x -k final/Noon.zip final/extract
echo "== final zip"; ls -l final/Noon.zip; shasum -a 256 final/Noon.zip
echo "== compare extract"; diff -r final/Noon.app final/extract/Noon.app && echo "contents identical"
echo "== extracted: codesign, staple, gatekeeper"
codesign --verify --deep --strict --all-architectures final/extract/Noon.app; echo "codesign exit $?"
xcrun stapler validate final/extract/Noon.app; echo "validate exit $?"
spctl -a -vvv -t exec final/extract/Noon.app 2>&1; echo "spctl exit $?"
} > notarize.txt 2>&1
cat notarize.txt
