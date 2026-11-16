#!/bin/bash
# PL8: the patch corpus Core's parser is tested on, printed by real `git diff` with
# the runtime's arguments (Runtime/src/review.rs `diff_args`; `-M` once, for a
# rename). Writes Core/Tests/AtlasCoreTests/Fixtures/Patches/*.patch and the Git
# version used. Disposable repository; nothing else is touched.
set -euo pipefail
cd "$(dirname "$0")/.."
out=Core/Tests/AtlasCoreTests/Fixtures/Patches
repo=$(mktemp -d "${TMPDIR:-/tmp}/atlas-patch-corpus.XXXXXX")
trap 'rm -rf "$repo"' EXIT
g() { git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid -c core.autocrlf=false "$@"; }
args=(--patch --no-ext-diff --no-textconv --no-color --no-renames --ignore-submodules=none)
g init -q
seq 1 60 | sed 's/^/line /' > "$repo/long.txt"
printf 'fn main() {\n    let a = 1;\n    println!("{}", a);\n}\n' > "$repo/main.rs"
printf 'no newline at end' > "$repo/tail.txt"
printf 'one\r\ntwo\r\nthree\r\n' > "$repo/crlf.txt"
printf 'mode\n' > "$repo/script.sh"
printf 'gone\nsoon\n' > "$repo/deleted.txt"
printf 'rename me\nplease\n' > "$repo/old-name.txt"
printf '\x00\x01\x02binary' > "$repo/blob.bin"
g add -A && g commit -qm base
base=$(g rev-parse HEAD)
# Two hunks far apart, with changed words in a line.
sed -i '' -e 's/^line 5$/line five, changed/' -e 's/^line 50$/line fifty/' "$repo/long.txt"
printf 'fn main() {\n    let a = 2;\n    let b = "two";\n    println!("{} {}", a, b);\n}\n' > "$repo/main.rs"
printf 'no newline at the end' > "$repo/tail.txt"
printf 'one\r\nTWO\r\nthree\r\n' > "$repo/crlf.txt"
chmod +x "$repo/script.sh"
rm "$repo/deleted.txt"
printf 'brand new\nfile\n' > "$repo/added.txt"
printf '\x00\x01\x03binary' > "$repo/blob.bin"
g mv old-name.txt new-name.txt
g add -A
for name in long.txt main.rs tail.txt crlf.txt script.sh deleted.txt added.txt blob.bin; do
    g diff "${args[@]}" "$base" -- "$name" > "$out/${name//./-}.patch"
done
g diff --patch --no-color -M "$base" -- old-name.txt new-name.txt > "$out/rename.patch"
git --version > "$out/git-version.txt"
ls "$out"
