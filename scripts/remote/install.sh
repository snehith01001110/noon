#!/bin/sh
# SH2: puts Noon's helper (atlas-runtime) on a host. The app sends it over
# its ssh connection in two commands, both plain in any login shell (sh, bash,
# zsh, fish, csh): `mkdir -p .noon && cat > .noon/install.sh` with this file on
# stdin, then `sh .noon/install.sh BUILD SHA256 SIZE` with only the gzipped
# binary on stdin (a script read from stdin could read past itself into the
# binary). POSIX sh; every path quoted; no eval. Exit codes (the app maps each
# to one sentence):
#   2 usage, 3 unsupported computer, 4 not enough space in the home folder,
#   5 the upload doesn't match its checksum or size, 6 the binary doesn't run
#   (a wrong build, or a home folder mounted noexec), 7 couldn't place it,
#   1 anything else (a folder or file that couldn't be made: its message says).
# Prints `installed BUILD` last on success.
set -eu
umask 077

if [ "$#" -ne 3 ]; then echo "usage: install.sh BUILD SHA256 SIZE" >&2; exit 2; fi
build=$1; sum=$2; size=$3
case "$build" in ''|*/*|.*|*[!A-Za-z0-9._+-]*) echo "bad build id" >&2; exit 2 ;; esac
case "$sum" in *[!0-9a-f]*|'') echo "bad checksum" >&2; exit 2 ;; esac
case "$size" in *[!0-9]*|'') echo "bad size" >&2; exit 2 ;; esac

system=$(uname -s); machine=$(uname -m)
bits=$(getconf LONG_BIT 2>/dev/null || echo 64)
case "$system $machine $bits" in
  "Linux x86_64 64") arch=x86_64 ;;
  "Linux aarch64 64"|"Linux arm64 64") arch=aarch64 ;;
  *) echo "unsupported: $system $machine ($bits-bit)" >&2; exit 3 ;;
esac

home=${HOME:?}
noon="$home/.noon"
runtime="$noon/runtime"
mkdir -p "$runtime"
chmod 700 "$noon"
# About 200 MiB: the binary, its unpacked copy and room for its data.
free_kib=$(df -Pk "$noon" | awk 'NR == 2 { print $4 }')
if [ -n "$free_kib" ] && [ "$free_kib" -lt 204800 ]; then
  echo "only $free_kib KiB free in $noon" >&2; exit 4
fi

# Each install stages in its own folder, so two at once never meet; a
# staging folder older than a day was left by an interrupted upload.
staging="$runtime/$build.tmp.$$"
find "$runtime" -maxdepth 1 -name '*.tmp.*' -mmin +1440 -exec rm -rf {} + 2>/dev/null || true
rm -rf "$staging"
mkdir -p "$staging"
# What's left on stdin is the gzipped binary.
cat > "$staging/atlas-runtime.gz"

got_size=$(wc -c < "$staging/atlas-runtime.gz" | tr -d ' ')
if command -v sha256sum >/dev/null 2>&1; then
  got_sum=$(sha256sum "$staging/atlas-runtime.gz" | awk '{ print $1 }')
else
  got_sum=$(shasum -a 256 "$staging/atlas-runtime.gz" | awk '{ print $1 }')
fi
if [ "$got_size" != "$size" ] || [ "$got_sum" != "$sum" ]; then
  rm -rf "$staging"
  echo "the upload doesn't match (size $got_size, expected $size)" >&2; exit 5
fi

gunzip -f "$staging/atlas-runtime.gz"
chmod 755 "$staging/atlas-runtime"
said=$("$staging/atlas-runtime" version 2>/dev/null || true)
if [ "$said" != "$build" ]; then
  rm -rf "$staging"
  echo "the helper doesn't run here (it said '$said')" >&2; exit 6
fi

if [ -d "$runtime/$build" ]; then
  # Already there (another Noon installed it meanwhile): keep that one.
  rm -rf "$staging"
else
  mv "$staging" "$runtime/$build" || { rm -rf "$staging"; exit 7; }
fi
mkdir -p "$noon/data"
chmod 700 "$noon/data"

# Keep this build and the newest other one; remove older builds that no
# runtime is using (a running one keeps its folder: its tasks' hooks name it).
in_use() {
  # /proc preserves the actual executable path even when HOME contains spaces.
  # A supervisor's hooks still need its build folder after the helper updates.
  for link in /proc/[0-9]*/exe; do
    executable=$(readlink "$link" 2>/dev/null || true)
    [ "$executable" = "$1/atlas-runtime" ] && return 0
  done
  # Conservative fallback for a restricted procfs; compare the complete prefix,
  # never awk's first whitespace-delimited word of a path.
  ps -eww -o args= 2>/dev/null | awk -v target="$1/atlas-runtime" '
    $0 == target || index($0, target " ") == 1 { found=1 }
    END { exit !found }
  '
}
kept=0
for folder in $(ls -1t "$runtime" 2>/dev/null); do
  case "$folder" in *.tmp.*) continue ;; esac
  [ "$folder" = "$build" ] && continue
  kept=$((kept + 1))
  [ "$kept" -le 1 ] && continue
  if in_use "$runtime/$folder"; then continue; fi
  rm -rf "${runtime:?}/$folder"
done

echo "installed $build"
