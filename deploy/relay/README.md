# Running your own relay for Noon for iPhone

Noon for iPhone reaches your Mac from any network by dialling the Mac's key
through iroh ([docs/PHONE.md](../../docs/PHONE.md)). Both stay connected to
one relay, which is how they find each other. Their traffic goes directly
when the two networks allow it, and through the relay otherwise.

The relay can't read what passes through it: the connection is encrypted
end to end between the phone and the Mac. It does see both devices' IP
addresses, their device keys and when they connect. Until you choose one,
Noon uses n0's public relays, which n0 offers for development and testing.
Your own relay keeps that information on a server you control.

This folder is everything needed to run one, with iroh-relay 1.7.0, the
version Noon's link is built and tested with:

| File | What it is |
| --- | --- |
| `relay.toml` | The relay's configuration: TLS by Let's Encrypt, rate limits, only clients with your token, no metrics server. |
| `token.env.example` | Where the token goes (kept out of `relay.toml`). |
| `iroh-relay.service` | A systemd unit: unprivileged, sandboxed, warnings and errors only in the journal. |
| `Containerfile` | The same relay in a container (Podman or Docker), unprivileged, the binary alone allowed to bind ports 80 and 443. |
| `check-relay.sh` | Asks the relay's `/healthz` over HTTPS; exit 0 when it's up. |

`scripts/test_relay_kit.sh` (in `scripts/verify.sh fast`) runs this
`relay.toml` with the real iroh-relay on a Mac, with a test certificate in
place of Let's Encrypt. It checks that `check-relay.sh` sees the relay
healthy, that Noon's gateway comes online through it with the token, and
that it doesn't with another token.

## What you need

- A small Linux server with a public IPv4 address (IPv6 too, if it has
  one). One CPU and 512 MB of memory are plenty for a few people's phones.
  A typical small cloud server costs about $5 a month.
- A DNS name for it (`relay.example.com` below): an A record pointing at the
  server's IPv4 address, and an AAAA record for IPv6.
- These ports open to the internet: 443/tcp (the relay, and Let's
  Encrypt's TLS-ALPN-01 check), 80/tcp (captive-portal checks only) and
  7842/udp (QUIC address discovery, which helps the two ends find direct
  paths).

Put the relay near you: a phone's typing crosses it twice when it can't go
directly, and a far relay adds a lot to every keystroke (PH6 measured an
echo at 54 ms through a nearby relay and 336 ms through one an ocean away).

## Set it up (systemd)

On the server, as root:

1. **Install iroh-relay 1.7.0.** With Rust installed (`rustup`):

   ```sh
   cargo install --locked iroh-relay --version =1.7.0 --features server
   install -m 0755 ~/.cargo/bin/iroh-relay /usr/local/bin/iroh-relay
   ```

2. **The configuration.** Copy `relay.toml` to `/etc/iroh-relay/relay.toml`
   and change its two marked lines: `hostname` (your DNS name) and `contact`
   (an email address for Let's Encrypt's expiry notices).

3. **The token.** Make one and keep it in a file only root can read:

   ```sh
   umask 077
   printf 'IROH_RELAY_ACCESS_TOKEN=%s\n' "$(openssl rand -hex 32)" > /etc/iroh-relay/token.env
   ```

4. **Start it.** Copy `iroh-relay.service` to
   `/etc/systemd/system/iroh-relay.service`, then:

   ```sh
   systemctl daemon-reload
   systemctl enable --now iroh-relay
   ```

   The first start asks Let's Encrypt for a certificate, which takes a few
   seconds. It's kept in `/var/lib/iroh-relay/certs` and renewed by the
   relay itself.

5. **Check it** from anywhere: `./check-relay.sh relay.example.com` prints
   `{"status":"ok","version":"1.7.0",…}`. `journalctl -u iroh-relay` shows
   any errors.

## Set it up (container)

With Podman (or Docker, the same commands), in this folder on the server:

```sh
cp token.env.example token.env   # then put a token from `openssl rand -hex 32` in it
chmod 600 token.env
# change hostname and contact in relay.toml
podman build -t noon-relay -f Containerfile .
podman run -d --name noon-relay --restart=always --env-file token.env \
  -v ./relay.toml:/etc/iroh-relay/relay.toml:ro -v noon-relay-certs:/var/lib/iroh-relay \
  -p 80:80 -p 443:443 -p 7842:7842/udp noon-relay
./check-relay.sh relay.example.com
```

## Tell Noon

On the Mac: Settings → iPhone → Relay → **Change…**, and enter

```text
https://relay.example.com/?token=<your token>
```

The Relay row then shows `relay.example.com` and whether the Mac reaches
it. iPhones connected at that moment move to the new relay; any other paired
iPhone has to pair again. New pairing codes carry the new relay.

## The token

With the token, the relay carries only Noon's devices that you paired, so
no one else can use your server's bandwidth. It's sent to the relay as
`Authorization: Bearer`, never as part of the address the phone dials.
The token is in the pairing code and on each paired iPhone, so treat it
like a password. To change it, put a new token in `token.env`, restart the
relay and enter the new address in Noon; iPhones connected at that moment
follow.

Without a token, replace `access.shared_token = [...]` in `relay.toml` with
`access = "everyone"`. Anyone who knows the relay's name can then use it;
the rate limits still bound what each client sends.

## What it keeps

The unit and the container run iroh-relay with `RUST_LOG=warn`: warnings
and errors only, with no line for each connection it carries (a refused
one, without the token, is a warning that names no address or key). The
metrics server is off. The relay keeps only its certificate on disk; who is connected is held
in memory and gone when the relay stops.

## Keeping it up to date

Stay on iroh-relay 1.x; this kit is checked with 1.7.0. Before a newer
version, run `scripts/test_relay_kit.sh` with the version changed in it and
in the `Containerfile`.
