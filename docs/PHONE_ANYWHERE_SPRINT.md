# The phone anywhere sprint (PH6–PH14)

Written on December 18, 2026, at the user's request: "I don't want to rely
on Tailscale … this is an open source project and there will be users that
… don't have Tailscale installed … users can just download the app, scan
the QR code and have it work. There should be no dependency on another
application."

## Status

- **PH13 passed** (December 18): `scripts/test_phone_link.sh
  --interruptions` (the app tier) checks relay and gateway restarts, the
  path moving from the relay to direct, a relay-only phone, two phones on
  one task, and quiet phones and a quiet Mac. A direct path lost
  mid-session is left to the checklist (it needs a firewall rule). One
  fresh review: one major (the quiet-phone test's clock), repaired and
  confirmed. Evidence: `build/PH13/`. PH6–PH13 are done; the relay
  choice and PH14 are the user's.
- **PH12 passed** (December 18): Settings → iPhone says whether the Mac is
  reachable from anywhere and keeps it awake while it's plugged in; the Mac
  says `bye` before it sleeps or quits and `back` when it wakes; the phone
  tells apart no network, the Mac asleep or Noon closed, the relay
  unreachable and the Mac not answering. One fresh review: one major (a
  stale sleep `bye`), repaired and confirmed. Evidence: `build/PH12/`.
- **PH11 passed** (December 18): `deploy/relay/` runs iroh-relay 1.7.0 for
  Noon (Let's Encrypt, a per-client limit, a token, no metrics; a systemd
  unit, a container, a start script that refuses an open or placeholder
  setup, a health check, a README), and a relay that wants a token is
  `https://<name>/?token=<token>` everywhere Noon names a relay. Checked by
  `scripts/test_relay_kit.sh` (the real iroh-relay) and the image built and
  run with Apple's container. One fresh review: four majors (the token's
  change order, the container steps, the kit check under LibreSSL, limits
  iroh-relay ignores), repaired and confirmed. Evidence: `build/PH11/` of
  the main checkout.
- **PH10 passed** (December 18): the Mac's SSH side is gone
  (PhoneAuthorizedKeys, SSH-era phones in PhoneBridge and the book, `rekey`
  and `rekeyed`, version 2 codes). At start Noon removes the
  `noon-iphone:` lines an older build wrote for its own data folder
  (`PhoneSSHCleanup`), every other line kept byte for byte. One fresh
  review: one major (Help's privacy text called the relay a fallback; both
  ends stay connected to it), repaired and confirmed. Evidence:
  `build/PH10/` of the main checkout.
- **PH9 passed** (December 18): the phone pairs and connects over NoonLink
  (PHONE.md, "The iPhone app"); its SSH is gone. Checked end to end by
  `scripts/test_phone_link.sh` (the probe and the kit's client through the
  real gateway) and by hand through n0's public relay. One fresh review: one
  major (ARCHITECTURE.md's SSH path), repaired and confirmed. Evidence:
  `build/PH9/` of the main checkout.
- **PH8 passed** (December 18): pairing version 3 on the Mac,
  Settings → iPhone without Remote Login and with a Relay row, Core's
  `PhoneLinkController` (PHONE.md, "Pairing"). Checked end to end by
  `scripts/test_phone_link.sh`. One fresh review found four majors, each
  repaired and confirmed: a relay change could stop halfway; a code could
  carry no relay; a phone told of a new relay could be stranded (phones now
  confirm with `relay_heard`); words false until PH9. Evidence:
  `build/PH8/` of the main checkout. The phone can't pair until PH9.
- **PH7 passed** (December 18): `noon-phone-gateway` and Core's
  `PhoneGateway` (PHONE.md, "The gateway"). One fresh review found four
  majors, each repaired and confirmed:
  - the app's last words before closing could be lost;
  - a used pairing came back after a restart;
  - strangers could hold memory while a pairing was open;
  - the gateway's crates had no license notices.
  Then its four smaller points were taken and confirmed. Evidence:
  `build/PH7/` of the main checkout.
- **PH6 passed** (December 18; `noon-phone/link`; numbers in
  `build/PH6/results.md` of the main checkout).

  | Bar | Result |
  | --- | --- |
  | Cold connect through a relay under 2 s | 8–17 ms through a local relay; 223–238 ms through n0's relay on the internet |
  | Echo p95 within 20 ms of direct | 0.23 ms through the local relay against 0.19 ms direct |
  | The iOS app no more than 12 MB larger | 9.1 MB |
  | The gateway no more than 20 MB | 5.3 MB |

  - Direct paths took over within about 40 ms on this Mac.
  - An iOS simulator process dialled a Mac process by key, through both
    relays (`scripts/ios_probe.sh`). The probe cleans up whatever way it
    ends: a failure, an interruption or success.
  - One fresh review: no blockers, two majors, both repaired:
    - the home relay could move;
    - the probe could leave a simulator booted and the Mac stand-in
      running.
  - Three findings:
    - **The phone must dial the Mac's home relay.** Given a list, the Mac
      picks one itself; the first run through n0's four relays dialled
      another and timed out. iroh also picks again on its own: after every
      restart, and whenever another relay answers 1.5 times faster. A phone
      asleep through such a change would lose the Mac (PH6's review). So
      **the Mac uses exactly one relay**, the one in the QR code.
      `LinkConfig` takes one, not a list. Changing it is the user's explicit
      act (PH8).
    - **The relay's distance from the Mac sets relayed latency.** Through
      each of n0's relays in turn, with both ends on this Mac, an echo
      took:

      | Relay | Echo p50 |
      | --- | --- |
      | US West | 54 ms |
      | US East | 166 ms |
      | Europe | 336 ms (p95 928 ms) |

      Where a relay setting offers several (n0's four, or Noon's regions
      later), the Mac measures them and pins the nearest only when no phone
      is paired yet, or when the user changes the relay setting. A later
      pairing reuses the pinned relay, so it can't strand another phone.
      The pin never moves on its own.
    - **`strip = true` in a release profile breaks proc macros** when
      building for another target. The build-override keeps their symbols.
    - **Router port mapping is the gateway's only** (the crate's
      `portmapper` feature). The phone saves 1.1 MB without it.

**Executor and reviewer:** Opus 5.5 at high effort (the standing choice;
untagged), with one fresh review per ticket (AGENTS.md). Written by Opus 5.5
(session metadata).

## What the user gets

1. They install Noon for iPhone.
2. On the Mac, Settings → iPhone → Pair iPhone… shows a QR code. The user
   scans it.
3. The phone shows the Mac's tasks, at home, on cellular, in an office or
   abroad. Nothing else gets installed on either device, and nothing gets
   turned on in System Settings: no Tailscale, no Remote Login, no port
   forwarding, no account.

When the phone can't reach the Mac, it says why in words: the Mac is asleep
or offline, Noon isn't open, or the relay can't be reached.

## What can't be avoided

A phone on cellular sits behind its carrier's NAT. Over 90 % of cellular
networks run carrier-grade NAT (the 2016 CGN study below). A Mac at home sits
behind its router. Neither can accept a connection the other starts.

They can still meet, through a server on the internet that both connect
out to:

- **Introductions.** Once introduced, about 9 connections in 10 go direct
  between the two devices (hole punching), per iroh's numbers. The IPFS
  measurement below found about 70 %.
- **Relaying.** The relay carries the traffic of the rest, and of every
  connection while a direct path is being built.

So "no other app" can be met in full, but "no server anywhere" can't. Noon
for iPhone needs a relay. That's the same for Tailscale (its coordination
server and DERP relays), cmux, Happy and every app of this kind. What Noon
can promise:

- **The relay can't read anything.** It carries end-to-end encrypted bytes
  between keys that met through the QR code.
- **It isn't a dependency on another company.** It's open source, and
  anyone can run their own: the relay's address travels in the QR code.

## Research (December 18)

| Option | How it reaches the Mac | Verdict |
| --- | --- | --- |
| **iroh 1.x** (n0, Rust, MIT/Apache-2.0) | QUIC dialled by public key. Direct when the NATs allow, through a relay over HTTPS otherwise. Paths change in one connection: the relay carries traffic while a new direct path is built (Wi-Fi to cellular). TLS 1.3 with the endpoints' raw keys, so the relay sees ciphertext. Self-hostable `iroh-relay`. | **Chosen.** |
| A relay of our own (Cloudflare Durable Objects or a small server) + Noise or SSH inside | Every byte relayed, with crypto we'd assemble and own. About $5–20 a month for 1,000 Macs on Durable Objects (the worked estimate below). | The fallback if PH6's measurements fail. |
| Embedded Tailscale (tsnet/libtailscale), Headscale | Still Tailscale's accounts and coordination server, or one we'd run. | Rejected: the dependency the user ruled out. |
| WebRTC data channels | ICE/STUN/TURN, plus a signalling server, plus Google's libwebrtc (very large). | Rejected: more servers and weight for the same result as iroh. |
| SSH to macOS's sshd (today) | Needs Remote Login turned on, an `authorized_keys` edit, and a network path to port 22, so Tailscale away from home. | Retired by PH10. |

Facts behind the choice:

- **iroh 1.0** shipped on June 15, 2026. Its official languages include
  Swift for iOS (device and simulator) and macOS.
- **Its numbers:** "roughly 9 out of 10 connections go direct", and "95 % of
  data transferred in a connection" passes directly. All traffic is end to
  end encrypted. A relay sees the endpoints' IDs and IP addresses, which
  endpoints are paired, and byte counts, and the docs say it stores none of
  them.
- **Prior art: cmux.** It's a terminal app with an iPhone client. In June
  2026 it made iroh its default transport and Tailscale opt-in, "no VPN
  install, no network setup":
  - its iPhone simulator dialled a Mac process by key alone in 0.50–1.03 s;
  - the app grew by about 7.7 MB per architecture slice;
  - it wraps iroh in a ~400-line Rust staticlib with a small blocking C API
    of its own, rather than n0's generated Swift package;
  - it uses no Noise layer: QUIC's raw-key TLS already authenticates the
    dialled key.
- **The gaps in n0's own Swift bindings (v1.0–v1.2):** no numeric close
  codes and no keep-alive setting (an OpenClaw pull request). They also
  ship as a prebuilt binary.
- **Which relays to use:**
  - n0's public relays are "suitable for development and testing",
    rate-limited and without guarantees.
  - n0's shared relays (Pro) cost $19 a month, with 100 GB included,
    $0.09/GB after it, a 5 MB/s limit and authentication.
  - A dedicated relay costs $199 a region.
  - Self-hosting `iroh-relay` is free and needs a server with a public IP,
    a DNS name and TCP 80/443 (Let's Encrypt is built in). It can carry
    traffic only for chosen endpoints (by ID, a shared token or a callback)
    and rate-limit them. Its rate limiting is off by default.
- **The Durable Objects alternative:** 1,000 Macs each holding a hibernated
  WebSocket, plus 1,000 hours a month of phone sessions at 20 messages a
  second, comes to about $8–20 a month on the $5 plan. Outgoing messages and
  protocol pings are free, there's no egress charge, and incoming messages
  are billed at 20:1.

Sources:

- [iroh 1.0](https://www.iroh.computer/blog/v1)
- [shared relays and prices](https://www.iroh.computer/blog/shared-relays)
- [iroh FAQ](https://docs.iroh.computer/about/faq)
- [relays](https://docs.iroh.computer/concepts/relays.md)
- [self-hosted relay](https://docs.iroh.computer/iroh-services/relays/self-hosted.md)
- [rate limiting](https://docs.iroh.computer/relays/rate-limiting)
- [Swift](https://docs.iroh.computer/languages/swift.md)
- [cmux's design](https://github.com/manaflow-ai/cmux/blob/main/plans/feat-ios-iroh/DESIGN.md)
- [OpenClaw's iroh FFI](https://github.com/openclaw/openclaw/pull/194174)
- [Durable Objects pricing](https://developers.cloudflare.com/durable-objects/platform/pricing/)
- [NAT traversal measurement, about 70 %](https://arxiv.org/abs/2510.27500)
- [CGN in cellular networks](https://arxiv.org/abs/1605.05606)

## Design

```text
iPhone: NoonPhone ─ NoonClient ─ NoonLink (Rust staticlib, iroh)
          │   QUIC, direct when possible, else through the relay (HTTPS)
          ▼
Mac:    noon-phone-gateway (Rust, iroh) ──> phone-<id>.sock
          │                                   │
          └── allowlist, pairing secrets ── Noon.app: PhoneBridge ─ PhoneRelay ─ runtime
```

- **The phone protocol doesn't change.** It's the same JSON lines (`hello`,
  `open`, `input`, `tasks`, `output`…), over one QUIC stream instead of an
  SSH channel. `rekey` and `rekeyed` are retired. PhoneRelay, the socket
  server and the terminal's size hold stay as they are.
- **`noon-phone-gateway` replaces sshd and its forced command.**
  - It's a small Rust binary built and embedded like `atlas-runtime`.
  - The app starts it while a phone is paired or the pairing sheet is open.
    It exits when its standard input closes, so it never outlives Noon.
  - It holds the Mac's iroh key (32 bytes, 0600, in the data folder).
  - It accepts a connection only from an endpoint on the allowlist the app
    writes, and joins it to that phone's `phone-<id>.sock`. A stranger who
    knows the Mac's key reaches nothing.
  - It is the only code that touches the network, in its own process, so a
    fault in it can't take the app down.
- **NoonLink is ours: one Rust crate over iroh with a C API of about ten
  calls.**
  - The calls: bind, id, connect, accept, read, write, close, status.
  - It's built from source into an XCFramework (iOS device, iOS simulator,
    macOS arm64) by a script, not downloaded prebuilt.
  - The macOS slice lets NoonPhoneKit's tests and `noon-phone-probe` run
    the real phone path on this Mac.
- **Pairing, version 3.**
  - The QR code carries:
    - the Mac's name;
    - its endpoint ID;
    - the relay's URL;
    - its LAN addresses (a hint; iroh finds paths itself);
    - a one-time secret: 32 random bytes, good for 10 minutes, used once.
  - **No private key is ever in the code.** The phone makes its own key when
    it scans, dials the Mac and sends the secret first. The gateway checks
    it (in constant time, then spends it), and the app adds the phone's
    endpoint ID to the allowlist.
  - As today, someone who sees the code before the phone uses it could pair
    instead. The sheet says so, and the secret is spent on first use.
  - Replacing a pairing shows the Mac's name and a short fingerprint of its
    key, as today.
- **One relay, and no dependency on n0's discovery service.** The Mac's
  endpoint is given exactly one relay, so its home relay can't move by
  itself (PH6). The phone dials that relay and the addresses from the code.
  When the user changes the relay in Settings:
  - phones connected at that moment are told (a `relay` message);
  - others say they must pair again.
- **Relays.**
  - Noon's default relay is the user's decision (Waiting on the user). It
    is written once in the app's configuration.
  - Settings → iPhone → Relay lets anyone choose their own (`deploy/relay/`
    says how to run one).
  - Tests run a local `iroh-relay` and never touch the internet.
  - Until the default is decided, hands-on builds use one of n0's public
    relays, the nearest when the first phone pairs (for development and
    testing).
- **The Mac must be awake.** An asleep Mac can't answer, whatever the
  transport. Settings → iPhone offers "Keep this Mac awake while it's
  plugged in", an idle-sleep assertion held only on power and while a phone
  is paired. It says that closing the lid still sleeps the Mac.

## Tickets

Each ticket defines its result and checks before it starts and has one fresh
review. They merge in order.

- **PH6, the measurement that can fail (NoonLink spike).**
  - The `noon-link` crate over iroh, pinned. It runs two endpoints on this
    Mac through a local `iroh-relay`, relay-only and then direct.
  - It is built for the iOS device and simulator, and an iOS simulator app
    dials a Mac process by key.
  - Bars:
    - a cold connect through the relay under 2 s;
    - 1-byte echo p95 through the local relay within 20 ms of direct;
    - the iOS app no more than 12 MB larger;
    - the gateway binary no more than 20 MB.
  - Missing a bar means stopping and reporting, with the alternative (our
    own relay with Noise) costed again.
- **PH7, the gateway.**
  - `noon-phone-gateway`: the Mac's key, the allowlist file, pairing
    secrets over standard input, and bridging to the phone sockets. Built
    and embedded by an Xcode phase.
  - Core's `PhoneGateway` starts and stops it, restarts it with backoff, and
    tells a restarted gateway the allowed phones and open pairings again.
    PhoneBridge adopts it in PH8, with pairing v3.
  - Checks:
    - Rust tests with a local relay: an unknown endpoint refused, a spent
      secret refused, an expired secret refused, two phones kept apart;
    - the gateway exits when Noon does (its standard input closes, a
      SIGKILL of the app);
    - a private Debug build.
- **PH8, pairing v3 and the Mac's settings.**
  - Settings → iPhone works without Remote Login: the QR code, the list of
    paired phones, Remove.
  - The link format is version 3. The phone gains it in PH9 (until then it
    says a version 3 code needs a newer Noon for iPhone), so refusing
    version 2 links moved there.
  - The Relay row. Changing it tells connected phones and marks the
    others as needing to pair again.
  - Renders: `settings-iphone`, `iphone-relay`, `iphone-preparing`,
    `iphone-pair`, `iphone-paired`.
- **PH9, the phone's transport.**
  - NoonClient over NoonLink: dial by key, reconnect with backoff, replay
    the open terminal, and say why it can't connect. Keychain holds the
    phone's key, on this device only.
  - The XCFramework script (`scripts/build-noon-link-xcframework.sh`), run
    by hand and by `scripts/test_phone_link.sh`: not an Xcode build step,
    since Xcode resolves the package's binary target before any build
    phase runs.
  - The phone's SSH goes (moved from PH10, since no phone was ever
    distributed): SSHLink, swift-nio-ssh, the rekey; Core's
    `PhoneSSHTests` and `test_phone_ssh.sh` become `PhoneProbeTests` over
    the gateway.
  - Pairing version 3 on the phone; a version 2 link is refused with words
    saying to pair again.
  - On `relay` (PHONE.md, the protocol), the phone stores the new relay in
    its Keychain before it answers `relay_heard`, so an answered change
    survives the app being killed.
  - `NSLocalNetworkUsageDescription` in the app's Info.plist, for direct
    paths on the home network (the simulator doesn't ask; PH6's review).
  - Checks: NoonPhoneKit tests on macOS through a local relay, the iOS
    simulator and device builds, `noon-phone-probe` end to end.
- **PH10, retire SSH.**
  - Remove the Mac's side: PhoneAuthorizedKeys, SSH-era phones in
    PhoneBridge and the book, `rekey` and `rekeyed`, version 2 codes
    (`PhonePairing`).
  - At Noon's start, remove the `authorized_keys` lines an older build
    wrote for its own data folder (tag `noon-iphone:`), leaving every other
    line byte for byte. No phone was ever distributed, so no pairing in the
    field is lost.
  - Update PHONE.md, PROTOCOL.md and the checklist.
- **PH11, the relay kit.**
  - `deploy/relay/`: an `iroh-relay` configuration (TLS by Let's Encrypt;
    rate limits on; access limited to Noon's endpoints by a token; no
    request logs), a systemd unit and a container file, a health check,
    and a page on running your own relay.
  - Putting it on a server is the user's (Waiting on the user).
- **PH12, staying reachable.**
  - "Keep this Mac awake while it's plugged in".
  - A reachability line in Settings → iPhone: "Reachable from anywhere
    through <relay>", or "Only on this network: the relay can't be
    reached".
  - The phone tells apart the Mac asleep or offline, Noon closed, and the
    relay unreachable.
- **PH13, end-to-end and interruption checks.**
  - `scripts/test_phone_link.sh`: the gateway, a local relay and the
    phone kit's client, through the relay and direct. It covers:
    - a relay restart;
    - a gateway restart;
    - the path moving from the relay to direct and back;
    - two phones on one task (the size hold);
    - a quiet phone dropped at 30 s.
  - Joins the app tier.
  - The checklist's rows for the user: cellular with Wi-Fi off, Wi-Fi to
    cellular mid-session, an office network, the Mac asleep, Noon closed.
- **PH14, distribution (the user's word only).** TestFlight, then the App
  Store, for "just download the app". Needs:
  - an App Store Connect record;
  - privacy answers (the relay sees IP addresses);
  - third-party notices (iroh and its dependencies, MIT/Apache-2.0);
  - no private API in the binary: PH6 left out noq's `fast-apple-datapath`,
    which names `sendmsg_x` and `recvmsg_x` (its review);
  - Apple's review.

## Decisions taken for the user

Say if any should change.

- **iroh over a relay of our own.** We get a direct path most of the time,
  vetted encryption, and path changes handled. The cost is a large
  dependency: about 8 MB on the phone and a gateway binary on the Mac.
- **SSH is retired, not kept beside iroh.** That keeps one path to test.
  Remote Login and `authorized_keys` edits were this feature's riskiest
  code (its reviews' blocker was there).
- **Our own small wrapper, built from source**, over n0's prebuilt Swift
  package. It's an open source build with no downloaded binaries, and it
  avoids the bindings' gaps.
- **The relay's URL travels in the QR code.** The phone has no settings.
- **Notifications while the phone app is closed stay out.** They need Apple
  push notifications and a server that sends them.

## Waiting on the user

- **Which relay Noon runs by default** (for 0.6.0 the user chose (C),
  n0's public relays, for now, December 19; (A) or (B) before the phone app
  reaches others):
  - **(A) Noon's own `iroh-relay`** on a small server: about $5 a month
    (Hetzner, DigitalOcean, Fly), plus a DNS record such as
    `relay.thenoonlight.com` at GoDaddy. It needs your account, and an
    update when iroh ships a relay fix. Recommended: under Noon's name, no
    third party sees your users' IP addresses, and it costs the least.
  - **(B) n0's shared relays (Pro):** $19 a month, 100 GB included, run by
    n0, with nothing to maintain.
  - **(C) n0's public relays:** free, but meant for development and testing
    only, rate-limited and without guarantees. Fine for you and friends,
    not for the public launch.
- **PH14, distribution**, when you want others to install it.
- **"Keep this Mac awake while it's plugged in" on by default** (PH12),
  taken for you: say if it should start off.
