#!/bin/sh
# Check HTTPS health and, with a gateway, a token-free relay connection.
# Usage: check-relay.sh relay.example.com [path/to/noon-phone-gateway [CA.der]]
set -eu
host="${1:?usage: check-relay.sh <relay hostname> [path/to/noon-phone-gateway [CA.der]]}"
answer="$(curl -fsS --max-time 10 "https://${host}/healthz")" || {
    echo "check-relay: https://${host}/healthz didn't answer" >&2
    exit 1
}
case "$answer" in
    *'"status":"ok"'*) ;;
    *) echo "check-relay: unexpected answer: $answer" >&2; exit 1 ;;
esac
if [ "$#" -ge 2 ]; then
    gateway="$2"
    root="${3:-}"
    set -- --pick-relay --relay "https://${host}/"
    if [ -n "$root" ]; then set -- "$@" --relay-root "$root"; fi
    if ! env -u NOON_RELAY_TOKEN "$gateway" "$@" >/dev/null; then
        echo "check-relay: ${host} passed HTTPS health but not the token-free relay check" >&2
        exit 1
    fi
fi
printf '%s\n' "$answer"
