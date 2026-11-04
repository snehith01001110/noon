# Shared by scripts/release/*.sh (P0.11; RC10/RC11's build/RC*/ scripts, tracked).
# Usage: <script> --rc N --source DIR [--out DIR] [--app PATH]
#   --rc N        the candidate's number; logs go to build/RC<N>/ in the main checkout
#   --source DIR  a checkout at the candidate commit (a temporary worktree:
#                 git worktree add ~/Developer/atlas-rc <commit>)
#   --out DIR     where the candidate's files go instead
#   --app PATH    the app to inspect, package or check instead of the build's
# Settings: ATLAS_SIGNING_IDENTITY, ATLAS_DEVELOPER_TEAM, ATLAS_NOTARY_PROFILE
# (the user's Developer ID and notarytool keychain profile by default).
set -u
RC="" SOURCE="" OUT="" APP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --rc) RC=${2:?}; shift 2 ;;
    --source) SOURCE=${2:?}; shift 2 ;;
    --out) OUT=${2:?}; shift 2 ;;
    --app) APP=${2:?}; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$RC" ] || { echo "--rc N is required" >&2; exit 2; }
[ -n "$SOURCE" ] || { echo "--source DIR (a checkout at the candidate commit) is required" >&2; exit 2; }
SOURCE=$(cd "$SOURCE" && pwd) || exit 2
SCRIPTS=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# The main checkout's build folder, even when these scripts run from a worktree.
MAIN=$(dirname "$(git -C "$SCRIPTS" rev-parse --path-format=absolute --git-common-dir)")
OUT=${OUT:-$MAIN/build/RC$RC}
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)
APP=${APP:-$OUT/Release/Build/Products/Release/Noon.app}
# Inside <out>, the app is named relative to it (as the reports always were);
# the scripts that write reports run from <out>.
REL=${APP#"$OUT"/}
IDENTITY=${ATLAS_SIGNING_IDENTITY:-Developer ID Application: Snehith Nayak (68YAY3V65J)}
TEAM=${ATLAS_DEVELOPER_TEAM:-68YAY3V65J}
NOTARY_PROFILE=${ATLAS_NOTARY_PROFILE:-atlas-notary}
export PATH="/opt/homebrew/bin:$PATH"
# The app's version and the source commit, for file names.
version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist"; }
short() { git -C "$SOURCE" rev-parse --short=7 HEAD; }
