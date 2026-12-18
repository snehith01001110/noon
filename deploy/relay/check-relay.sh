#!/bin/sh
# Is the relay up? Asks its /healthz over HTTPS; exit 0 and its answer when
# it says ok. Usage: check-relay.sh relay.example.com
set -eu
host="${1:?usage: check-relay.sh <relay hostname>}"
answer="$(curl -fsS --max-time 10 "https://${host}/healthz")" || {
    echo "check-relay: https://${host}/healthz didn't answer" >&2
    exit 1
}
case "$answer" in
    *'"status":"ok"'*) echo "$answer" ;;
    *) echo "check-relay: unexpected answer: $answer" >&2; exit 1 ;;
esac
