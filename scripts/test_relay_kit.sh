#!/bin/bash
# PH11: deploy/relay/'s configuration with the real iroh-relay 1.7.0, on this
# Mac. Builds iroh-relay into build/relay-kit (once; from crates.io), runs it
# through deploy/relay/start-relay.sh with deploy/relay/relay.toml as shipped
# but for what a laptop needs instead of a server (a self-signed certificate
# for 127.0.0.1, high ports), and checks:
# - start-relay.sh refuses a placeholder token and an unreadable file;
# - check-relay.sh finds the relay healthy;
# - noon-phone-gateway comes online through it with the token (given in
#   NOON_RELAY_TOKEN, as Noon does), and not with another (`?token=`).
# - the public profile accepts both a fresh install and an older phone's token.
# Nothing reaches the internet after the build.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
for v in $(env | grep '^GIT_TRACE2' | cut -d= -f1); do unset "$v"; done
kit=build/relay-kit
relay="${kit}/bin/iroh-relay"
if [[ ! -x "${relay}" ]] || ! "${relay}" --version 2>/dev/null | grep -q '1\.7\.0'; then
    # A debug build: quicker, and it reads the configuration as a release does.
    cargo install --locked --debug iroh-relay --version =1.7.0 --features server \
        --root "${kit}" --target-dir "${kit}/target"
fi
cargo build --locked --manifest-path noon-phone/link/Cargo.toml --bin noon-phone-gateway
gateway="$(cd noon-phone/link && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')/debug/noon-phone-gateway"

tmp="$(mktemp -d /tmp/noon-relay-kit.XXXXXX)"
pids=()
cleanup() { for pid in "${pids[@]:-}"; do [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true; done; rm -rf "${tmp}"; }
trap cleanup EXIT

# A server certificate (not a CA: TLS refuses a CA as the server's), trusted
# as the only root by the gateway and curl.
cat > "${tmp}/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = server
prompt = no
[dn]
CN = 127.0.0.1
[server]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = IP:127.0.0.1
CNF
# A named curve: macOS's own LibreSSL otherwise writes explicit parameters,
# which rustls can't read.
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
    -nodes -days 1 -config "${tmp}/cert.cnf" -keyout "${tmp}/default.key" -out "${tmp}/default.crt" 2>/dev/null
openssl x509 -in "${tmp}/default.crt" -outform der -out "${tmp}/root.der"
port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'; }
http_port="$(port)"; https_port="$(port)"; quic_port="$(port)"
token="$(openssl rand -hex 32)"

# Both shipped files, with only the laptop's differences replaced.
python3 - "${tmp}" <<PY
from pathlib import Path
import re, sys
replacements = [
    (r'^http_bind_addr = .*$', 'http_bind_addr = "127.0.0.1:${http_port}"'),
    (r'^hostname = .*$', 'hostname = "127.0.0.1"\nhttps_bind_addr = "127.0.0.1:${https_port}"\nquic_bind_addr = "127.0.0.1:${quic_port}"'),
    (r'^cert_mode = .*$', 'cert_mode = "Manual"'),
    (r'^cert_dir = .*$', 'cert_dir = "${tmp}"'),
    (r'^enable_metrics = .*$', 'enable_metrics = false\nrelay_urls = ["https://127.0.0.1:${https_port}/"]'),
]
for profile in ("relay.toml", "public.toml"):
    text = (Path("deploy/relay") / profile).read_text()
    for pattern, replacement in replacements:
        text, count = re.subn(pattern, replacement, text, count=1, flags=re.M)
        assert count == 1, (profile, pattern)
    (Path(sys.argv[1]) / profile).write_text(text)
PY

fail() { echo "test_relay_kit: FAILED: $1"; cat "${tmp}/relay.log" 2>/dev/null || true; exit 1; }
start=deploy/relay/start-relay.sh

# start-relay.sh refuses what would leave the relay open or on a known token.
if IROH_RELAY_ACCESS_TOKEN=replace-with-openssl-rand-hex-32 IROH_RELAY_CONFIG="${tmp}/relay.toml" \
    IROH_RELAY_BIN="${relay}" "${start}" > "${tmp}/refused.log" 2>&1; then
    fail "start-relay.sh started with the placeholder token"
fi
grep -q "no token of your own" "${tmp}/refused.log" || fail "$(cat "${tmp}/refused.log")"
if env -u IROH_RELAY_ACCESS_TOKEN IROH_RELAY_CONFIG="${tmp}/relay.toml" IROH_RELAY_BIN="${relay}" \
    "${start}" > "${tmp}/refused.log" 2>&1; then
    fail "start-relay.sh started with no token"
fi
if IROH_RELAY_ACCESS_TOKEN="${token}" IROH_RELAY_CONFIG="${tmp}/missing.toml" IROH_RELAY_BIN="${relay}" \
    "${start}" > "${tmp}/refused.log" 2>&1; then
    fail "start-relay.sh started without its configuration"
fi
grep -q "can't read" "${tmp}/refused.log" || fail "$(cat "${tmp}/refused.log")"

IROH_RELAY_ACCESS_TOKEN="${token}" IROH_RELAY_CONFIG="${tmp}/relay.toml" IROH_RELAY_BIN="${relay}" \
    RUST_LOG=warn "${start}" > "${tmp}/relay.log" 2>&1 &
pids+=($!)
check_health() {
    for _ in $(seq 50); do
        CURL_CA_BUNDLE="${tmp}/default.crt" deploy/relay/check-relay.sh "127.0.0.1:${https_port}" > /dev/null 2>&1 && break
        sleep 0.2
    done
    CURL_CA_BUNDLE="${tmp}/default.crt" deploy/relay/check-relay.sh "127.0.0.1:${https_port}" || fail "not healthy"
}
check_health

# The gateway's first `ready` says whether it reached its relay (it waits up
# to 15 s for it).
# $3, when given, is the token in NOON_RELAY_TOKEN.
first_ready() {
    local data="${tmp}/gw-$1"; mkdir -p "$data"
    python3 - "$gateway" "$data" "$2" "${tmp}/root.der" "${3:-}" <<'PY'
import json, os, subprocess, sys
gw, data, relay, root, token = sys.argv[1:]
env = dict(os.environ)
env.pop("NOON_RELAY_TOKEN", None)
if token:
    env["NOON_RELAY_TOKEN"] = token
p = subprocess.Popen([gw, "--data", data, "--relay", relay, "--relay-root", root],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
ready = json.loads(p.stdout.readline())
p.stdin.close(); p.wait(timeout=10)
# The relay it keeps, token and all: a gateway that lost its relay would
# read offline for the wrong reason.
expected = relay + ("?token=" + token if token else "")
print(ready["online"] if ready["relay"] == expected else "relay:" + str(ready["relay"]))
PY
}
good="$(first_ready good "https://127.0.0.1:${https_port}/" "${token}")"
bad="$(first_ready bad "https://127.0.0.1:${https_port}/?token=not-the-token")"
echo "with the token: online=${good}; with another: online=${bad}"
[[ "${good}" == "True" && "${bad}" == "False" ]] || fail "the token gate"
# Refused by the relay's access control, not lost on the way.
grep -q "denied our authentication" "${tmp}/relay.log" || fail "the relay didn't refuse the other token"
if CURL_CA_BUNDLE="${tmp}/default.crt" deploy/relay/check-relay.sh "127.0.0.1:${https_port}" \
    "${gateway}" "${tmp}/root.der" > "${tmp}/monitor.log" 2>&1; then
    fail "the public monitor passed a token-protected relay"
fi
grep -q "passed HTTPS health but not the token-free relay check" "${tmp}/monitor.log" || fail "$(cat "${tmp}/monitor.log")"

# Exercise the public profile on the same private loopback ports. An existing custom
# setup may still send its old token after a server switches profiles.
kill "${pids[0]}"; wait "${pids[0]}" 2>/dev/null || true
pids=()
env -u IROH_RELAY_ACCESS_TOKEN IROH_RELAY_CONFIG="${tmp}/public.toml" IROH_RELAY_BIN="${relay}" \
    RUST_LOG=warn "${start}" > "${tmp}/relay.log" 2>&1 &
pids+=($!)
check_health
public="$(first_ready public "https://127.0.0.1:${https_port}/")"
legacy="$(first_ready legacy "https://127.0.0.1:${https_port}/" "${token}")"
echo "public relay: without token online=${public}; with legacy token online=${legacy}"
[[ "${public}" == "True" && "${legacy}" == "True" ]] || fail "the public relay profile"
CURL_CA_BUNDLE="${tmp}/default.crt" deploy/relay/check-relay.sh "127.0.0.1:${https_port}" \
    "${gateway}" "${tmp}/root.der" || fail "the public relay monitor"
echo "test_relay_kit: ok"
