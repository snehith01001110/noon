#!/bin/bash
# The signed ZIP (Noon-<version>-arm64-signed-<commit>.zip), extracted and
# compared byte for byte, modes and links, with its signature, into <out>/package.txt.
source "$(dirname "$0")/common.sh"
need_app
cd "$OUT" || exit 1
Z="Noon-$(version)-arm64-signed-$(short).zip"
A=$REL
rm -f "$Z"; rm -rf extract; ditto -c -k --norsrc --keepParent "$A" "$Z"; mkdir extract; ditto -x -k "$Z" extract
S=$(mktemp -d)
{
echo "== zip"; ls -l "$Z"; shasum -a 256 "$Z"
echo "== compare"; diff -r "$A" extract/Noon.app && echo "contents identical"
(cd "$A" && find . -print0 | sort -z | xargs -0 stat -f "%Sp %N %Y") > "$S/modes-a.txt"; (cd extract/Noon.app && find . -print0 | sort -z | xargs -0 stat -f "%Sp %N %Y") > "$S/modes-b.txt"
cmp "$S/modes-a.txt" "$S/modes-b.txt" && echo "modes and links identical ($(wc -l < "$S/modes-a.txt" | tr -d ' ') entries)"
echo "== extracted signature"; codesign --verify --deep --strict --all-architectures extract/Noon.app; echo "exit $?"
} > package.txt 2>&1
rm -rf "$S"
cat package.txt
