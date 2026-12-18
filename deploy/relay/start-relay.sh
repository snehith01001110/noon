#!/bin/sh
# Starts iroh-relay for Noon for iPhone (deploy/relay/README.md), after two
# checks iroh-relay doesn't make itself:
# - the configuration is readable (iroh-relay starts with its defaults, an
#   open relay on plain HTTP, when it can't see the file);
# - with access.shared_token, a token of your own is set
#   (IROH_RELAY_ACCESS_TOKEN), not missing and not a placeholder.
# Installed as /usr/local/bin/start-iroh-relay by the README's steps and in
# the Containerfile.
set -eu
config="${IROH_RELAY_CONFIG:-/etc/iroh-relay/relay.toml}"
relay="${IROH_RELAY_BIN:-iroh-relay}"
if [ ! -r "$config" ]; then
    echo "start-iroh-relay: can't read $config" >&2
    exit 1
fi
if grep -q '^[[:space:]]*access\.shared_token' "$config"; then
    case "${IROH_RELAY_ACCESS_TOKEN:-}" in
        "" | set-in-token.env | replace-with-openssl-rand-hex-32)
            echo "start-iroh-relay: no token of your own in IROH_RELAY_ACCESS_TOKEN (token.env)" >&2
            exit 1
            ;;
    esac
fi
exec "$relay" --config-path "$config"
