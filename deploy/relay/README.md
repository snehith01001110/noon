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
| `relay.toml` | The relay's configuration: TLS by Let's Encrypt, a limit on what each client sends, only clients with your token, no metrics server. |
| `public.toml` | Noon's production profile: accountless access, lower per-client limits and no metrics listener. |
| `token.env.example` | Where the token goes (kept out of `relay.toml`). |
| `start-relay.sh` | Installed as `start-iroh-relay`: refuses to start when `relay.toml` can't be read (iroh-relay would start an open relay on its defaults) or the token is missing or a placeholder, then runs iroh-relay. |
| `iroh-relay.service` | A systemd unit: unprivileged, sandboxed, warnings and errors only in the journal. |
| `Containerfile` | The same relay in a container (Podman or Docker), unprivileged, the binary alone allowed to bind ports 80 and 443. |
| `check-relay.sh` | Checks HTTPS health and, with a gateway binary, a token-free iroh connection. |

`scripts/test_relay_kit.sh` (in `scripts/verify.sh fast`) runs this
`relay.toml` through `start-relay.sh` with the real iroh-relay on a Mac,
with a test certificate in place of Let's Encrypt. It checks that
`check-relay.sh` sees the relay healthy, that Noon's gateway comes online
through it with the token and not with another, and that `start-relay.sh`
refuses a placeholder token and an unreadable configuration. It also checks
the public profile with a new client and a client still sending its old token.

## Noon's production pair

Run `relay.thenoonlight.com` and `relay2.thenoonlight.com` on separate hosts.
Follow the systemd steps below with `public.toml` installed as
`/etc/iroh-relay/relay.toml` on each host. Set each host's DNS name and certificate
contact. The public profile needs no token, so any iroh client can reach a relay.
Noon's pairing still controls who can connect to a Mac.

- Every hour the "Relays" workflow (`.github/workflows/relays.yml`) runs
  `check-relay.sh <hostname> <path/to/noon-phone-gateway>` for each public relay from
  GitHub's machines: HTTPS, then a connection as a token-free client. Three failures in
  a row fail that relay's job, so one failed relay is visible while the other still
  serves phones, and GitHub emails the maintainer. Runs can start late, and GitHub
  stops scheduled workflows after 60 days without activity in the repository.
- Set the provider's own alerts on each host's outbound traffic, before the included
  transfer is used up.
- The profile limits each client to 256 KiB/s sustained and a 1 MiB burst.
  At 40 KiB/s, a relay-only terminal streaming eight hours a day would use about
  33 GiB in 30 days before overhead. A single client at the full limit could use
  about 633 GiB in 30 days. These are egress estimates. The relay limits clients
  individually, and host traffic can exceed the included transfer.
- Verify both public endpoints before enabling them as defaults. After the HTTPS
  health checks, use the Mac's gateway with `--pick-relay` and both URLs. Both
  must answer a token-free relay connection. Exercise an outage and restart
  with disposable relay instances via `testEitherRelayMayGo`. Keep the live pair
  serving during that test. The Mac's release carries the new defaults.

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

1. **Install iroh-relay 1.7.0 and the start script.** With Rust installed
   (`rustup`), in this folder:

   ```sh
   cargo install --locked iroh-relay --version =1.7.0 --features server
   install -m 0755 ~/.cargo/bin/iroh-relay /usr/local/bin/iroh-relay
   install -m 0755 start-relay.sh /usr/local/bin/start-iroh-relay
   ```

   Building takes more memory than running the relay: on a server with
   less than 2 GB, add swap first, or build on another Linux computer of the
   same architecture and copy the binary.

2. **The configuration.** Change the two marked lines of `relay.toml`:
   `hostname` (your DNS name) and `contact` (an email address for Let's
   Encrypt's expiry notices). Then install it, readable by everyone (the
   relay runs as an unprivileged user):

   ```sh
   install -d -m 0755 /etc/iroh-relay
   install -m 0644 relay.toml /etc/iroh-relay/relay.toml
   ```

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
   seconds. It's kept in `/var/lib/iroh-relay/certs`, with the Let's
   Encrypt account's key, and renewed by the relay itself.

5. **Check it** from anywhere: `./check-relay.sh relay.example.com` prints
   `{"status":"ok","version":"1.7.0",…}`. `journalctl -u iroh-relay` shows
   any errors.

## Set it up (container)

With Podman (or Docker: the same commands with `docker`), in this folder
on the server, as root: a rootless container can't publish ports 80 and
443, and its network hides clients' addresses from the relay's address
discovery.

```sh
cp token.env.example token.env   # then put a token from `openssl rand -hex 32` in it
chmod 600 token.env
# change hostname and contact in relay.toml
sudo podman build -t noon-relay -f Containerfile .
sudo podman run -d --name noon-relay --restart=always --env-file token.env \
  -v ./relay.toml:/etc/iroh-relay/relay.toml:ro,Z -v noon-relay-certs:/var/lib/iroh-relay \
  -p 80:80 -p 443:443 -p 7842:7842/udp noon-relay
sudo systemctl enable podman-restart.service   # Podman only: starts it again after a reboot
./check-relay.sh relay.example.com
```

`:Z` lets the container read `relay.toml` on hosts that enforce SELinux
(Fedora, RHEL and their relatives); elsewhere it changes nothing. A
container that can't read it stops with "can't read
/etc/iroh-relay/relay.toml" (`sudo podman logs noon-relay`) rather than
starting an open relay.

## Tell Noon

On the Mac: Settings → iPhone → Relay → **Change…**, and enter

```text
https://relay.example.com/?token=<your token>
```

Settings then shows `relay.example.com` and whether the Mac reaches it.
iPhones connected at that moment move to the new relay, the others the next
time they connect: until then the Mac also stays at the old one, so keep that
running. New pairing codes carry the new relay. A second relay of your own, in
another place, can be the spare (the same window): iPhones use it when the
first doesn't answer.

## The token

With the token, the relay carries only Noon's devices that you paired, so
no one else can use your server's bandwidth. It's sent to the relay as
`Authorization: Bearer`, never as part of the address the phone dials.
The token is in the pairing code and on each paired iPhone, so treat it
like a password, and give Noon an `https://` address (an `http://` one,
for a relay on your own network, sends it in the clear). On the Mac, Noon
passes it to its gateway in the environment, not on the command line.

To change it, in this order (the other order strands the iPhones that can
reach the Mac only through this relay):

1. In Noon, enter the address with the new token. iPhones connected at that
   moment take it; Settings then says the relay can't be reached, because the
   relay still wants the old token.
2. On the server, put the new token in `token.env` and restart the relay
   (`systemctl restart iroh-relay`, or `sudo podman restart noon-relay`).
   The Mac and the iPhones reconnect by themselves.

An iPhone that wasn't connected then still has the old token: it takes the new
one the next time it connects on the Mac's network or through a spare relay,
and has to pair again if it can do neither.

Without a token, replace `access.shared_token = [...]` in `relay.toml` with
`access = "everyone"` (no `token.env` is needed then; leave `--env-file`
out of the container's command). Anyone who knows the relay's name can then
use it; the per-client limit still bounds what each one sends.

## What it keeps

The unit and the container run iroh-relay with `RUST_LOG=warn`, which skips
routine connection logs. Warnings can still include abbreviated endpoint IDs.
Review journal retention, forwarding and host logs before publishing the data
declaration. The metrics server is off. The relay's state directory holds its
certificate and the Let's Encrypt account's key. Active connections are held in
memory and gone when the relay stops.

## Keeping it up to date

Stay on iroh-relay 1.x; this kit is checked with 1.7.0. Before a newer
version, run `scripts/test_relay_kit.sh` with the version changed in it and
in the `Containerfile`. After changing `start-relay.sh`, install it again
(step 1) or rebuild the image.
