# Noon for iPhone

Noon for iPhone shows the tasks Noon has open on your Mac. Open one to watch
its terminal live and type to its agent, from any network. It's the user's
request of December 17, 2026 (PH1–PH5); since PH9 it needs nothing else
installed on either device: no Tailscale, no Remote Login, no port forwarding,
no account (the [phone anywhere sprint](PHONE_ANYWHERE_SPRINT.md), the user's
request of December 18).

It isn't on the App Store or TestFlight yet. Build it from
`noon-phone/NoonPhone.xcodeproj` (below).

## How it reaches the Mac

```text
iPhone ──NoonLink (iroh: direct, or through the relay)──> noon-phone-gateway ──> phone-<id>.sock
                                                                                      │
                          Noon.app: PhoneBridge ─ PhoneRelay ─ RuntimeClient ─ atlas-runtime
```

- **Dialled by key, not by address.** The phone dials the Mac's endpoint ID
  (its public key) with its own key, over QUIC, through `noon-phone/link`
  (iroh). It goes directly when the two can reach each other (the same Wi-Fi,
  or through NAT), and otherwise through the one relay the Mac keeps a
  connection to, over HTTPS. The relay passes encrypted packets it can't
  read; only the holder of the Mac's key can answer.
- **No port to forward.** The gateway's only network socket is iroh's UDP
  socket on a port the system picks, for direct paths; strangers are refused
  at its handshake (below). The gateway joins each phone's stream to a Unix
  socket the Mac app serves for that phone, `phone-<id>.sock`, in its data
  folder (mode 0600 in the 0700 folder, peers of another user refused), only
  while that phone is paired.
- **The Mac app relays, not the runtime.** The runtime takes one client at a
  time (PROTOCOL.md, "Connections"), and that client is the app. The app holds
  every computer's connection, so the phone also sees the tasks on SSH hosts.
- **Phones paired over SSH (PH1–PH5)** keep their `authorized_keys` line and
  socket on the Mac until PH10 removes them; the iPhone app no longer speaks
  SSH, so such a phone pairs again. Each line was
  `restrict,command="/usr/bin/nc -U '<data>/phone-<id>.sock'" ssh-ed25519 AAAA… noon-iphone:<id>`
  (`PhoneAuthorizedKeys`): Noon edits only lines that end in its tag and lead
  to its own data folder, atomically, keeping every other line byte for byte.

## The gateway (PH7; the app runs it since PH8)

The [phone anywhere sprint](PHONE_ANYWHERE_SPRINT.md) replaces sshd and the
forced command with `noon-phone-gateway` (`noon-phone/link/src/gateway.rs`).
It's embedded beside `atlas-runtime` by the "Build and embed phone gateway"
phase (`scripts/build-phone-gateway.sh`), and run by Core's `PhoneGateway`.

- **Its options:** `--data <folder>` (Noon's data folder) and
  `--relay <url>` (exactly one relay). For tests only: `--relay-root <der>`
  and `--relay-only`.
- **Measuring the relays:** `--pick-relay [--relay <url>]…` binds a
  throwaway key, prints `{"type":"relay","url":"…"}` for the relay it settled
  on (the nearest that answered within 15 s; n0's public relays when none is
  given) and exits; it fails with "none of the relays answered".
- **Its key:** `<data>/phone-link.key`, 32 bytes, mode 0600.
  - It's made on the first start, written whole and then linked into
    place, and never replaced.
  - A key file of the wrong size, or open to others, stops the gateway.
  - The key's public half is the Mac's endpoint ID.
- **Its lifetime:** it exits when its standard input closes, so Noon quitting
  or being killed ends it. `PhoneGateway` starts it again after an unasked
  exit (1, 2, 4, 8, 15, then 30 s) and repeats the allowed phones and the
  open pairings. A pairing that was used is forgotten at once, so it is never
  repeated, and its phone joins the allowed list. A stop followed by a start
  waits for the old gateway to exit. Pairings expire on a clock that keeps
  counting while the Mac sleeps. A gateway that exits with an error passes
  its stderr's last line to the app.

From the app, one JSON object a line on its standard input:

| Command | Fields | Meaning |
| --- | --- | --- |
| `allow` | `phones`: endpoint ID → phone ID | The phones let in. It replaces the list, and closes the connections of a phone left out. |
| `pairing` | `phone`, `secret` (32 bytes, base64), `expires_ms` | The endpoint that first presents `secret` becomes `phone`. It's spent on use and never lasts over 15 minutes. |
| `cancel_pairing` | `phone` | |

To the app, on its standard output:

| Event | Fields | Meaning |
| --- | --- | --- |
| `ready` | `id`, `relay`, `addrs`, `online` | Bound, and again whenever `online` or `addrs` change. `relay` is the one it was given; `online` says whether it's connected to it (the first `ready` waits up to 15 s for that). |
| `paired` | `phone`, `endpoint` | A phone presented an open pairing's secret. |
| `error` | `message` | A command it refused. Nothing changed. |

A phone ID is 1–32 lowercase letters and digits: it names
`<data>/phone-<id>.sock`.

**A phone's connection:**

- One QUIC stream (ALPN `dev.thenoonlight.noon/phone/1`).
- **A pairing phone's first line is** `{"type":"pair","secret":"…"}`. The
  gateway answers `{"type":"paired"}`, then joins the stream to the phone's
  socket. A phone already let in that presents its spent secret again (it was
  cut off before it kept "paired") gets the same answer, and nothing new is
  paired.
- **A paired phone starts with the protocol** (`hello`). The gateway passes
  its bytes on unchanged, its first line included.
- **When the gateway turns a phone away** once its stream is open, the words
  come first as a protocol line, `{"type":"error","message":"…"}`, and the
  stream ends. The gateway closes with the code only after the phone has
  closed, or after 5 s. The codes:
  - 1: not paired;
  - 2: the pairing code was used or expired;
  - 3: Noon isn't ready (the phone's socket isn't served, or too many unknown
    phones are connecting at once);
  - 4: removed in Settings (sent at once, with no line).
- **Each side's end reaches the other, as with `nc -U`.** When the phone
  stops sending, the app's socket is half-closed. When the app closes, the
  stream is finished, and the phone has 5 s to read the rest and close.
- **A stranger is refused at the handshake** whenever no pairing is open.
  While one is open, at most 64 unknown endpoints are heard at once, for 5 s
  each; one turned away frees its place at once.
- **A phone gets one stream** (the protocol's) and small receive windows
  (256 KiB a stream, 512 KiB a connection).

## Pairing

**Version 3 (PH8), over iroh.** Core's `PhoneLinkController` holds the
paired phones (`phones-v1.json`) and the relay (`phone-link-v1.json`), and
runs the gateway while a phone is paired over iroh or a pairing is being set
up. The app's `PhoneBridge` serves each listed phone's socket.

1. Settings → iPhone → **Pair iPhone…**. The sheet reads "Getting ready…"
   while Noon settles the relay and starts the gateway:
   - the user's own relay, when they chose one;
   - else the pinned relay, while any phone depends on it;
   - else the nearest of Noon's default relays, measured with
     `--pick-relay` and pinned. Until the default is decided (the sprint's
     "Waiting on the user") these are n0's public relays, meant for testing.
2. The QR code is `noon://pair#<base64url JSON>`. The JSON
   (`PhoneLinkPairing`) holds:
   - `v`: 3;
   - the phone's ID and the Mac's name;
   - `endpoint`: the Mac's endpoint ID (64 hex digits);
   - `relay`: the one relay the Mac keeps, whether or not it reaches it
     at that moment;
   - `addrs`: the Mac's direct addresses, for the same network;
   - `secret`: 32 random bytes, base64.

   **It carries no key.** The phone makes its own before it dials.
3. **The code works once, for 10 minutes.** The first endpoint to present
   the secret becomes that phone (the gateway's `paired`), and the sheet says
   so. Another phone presenting it afterwards is refused, as is any phone
   after the sheet closes, the 10 minutes pass or Noon quits. A phone paired
   again replaces its own row.

**Remove** forgets the phone: the gateway drops it at once, and the gateway
itself stops with the last phone.

**The relay** (Settings → iPhone → Relay → Change…): the user's own relay
(`https://` and a name, nothing after it), or Noon's default. When it
changes, the phones connected at that moment are told (`{"type":"relay",
"url":"…"}`). Those that answer `{"type":"relay_heard","url":"…"}` within
3 s keep their pairing; every other phone (away, suspended, or slow to
answer) is marked "pair it again", and the gateway stops letting it in.
Only then does the gateway move to the new relay. The choice is saved once
its relay is pinned: a change that fails (no default relay answers) leaves
the old relay and choice in force, and says why. A pairing waits for a
change in progress, and a change ends an open pairing (its sheet then
says it couldn't pair). Noon
measures and pins a relay only when nothing depends on the one pinned, or
when the user changes the setting, so a later pairing can't strand another
phone.

**On the phone (PH9).** The app reads only version 3 codes (`PairingCode`):
a version 2 code says it's from an older Noon on the Mac. It keeps the
pairing (`SavedPairing`: the code, the relay it dials now, whether the
secret was spent) and its own key (32 bytes, made once and kept across
pairings) in its Keychain, on that device only. It presents the secret
until the Mac accepts it, then its key alone. A link that would replace a
pairing asks first. A `relay` message is kept before it's answered, so a
change the Mac counted survives the app being closed.

**Version 2 (PH3, SSH), kept on the Mac until PH10.** Lines and sockets of
phones paired before PH8 stay; Settings says "Paired over SSH, which Noon
for iPhone no longer uses: remove it and pair it again.", and Remove deletes
the line as before. The iPhone app since PH9
can't use them. How such a pairing worked:

1. Noon made an Ed25519 key for the phone, wrote its line and showed a
   version 2 code (`PhonePairing`): the phone's ID; the Mac's name and user;
   its addresses (Tailscale's first, then `<LocalHostName>.local` and its
   private IPv4 addresses); the port (22) and the Mac's SSH host key; the
   key's 32-byte seed.
2. The phone kept the pairing in its Keychain, on that device only. A link
   replacing an existing pairing asks first, showing the Mac's name and its
   host key's fingerprint.
3. On its first connection the phone made its own key and sent its public
   half (`rekey`); the Mac put it in place of the code's key and answered
   `rekeyed`. Since PH8 the Mac answers any `rekey` that the phone is already
   paired: no version 2 pairing can be opened any more.

**Copy Link** puts the link on this Mac's pasteboard only (not Universal
Clipboard), marked concealed and transient so clipboard managers don't keep
it. Anyone who sees the code before the phone uses it can pair; the sheet
says so.

## The protocol (version 2)

One JSON object a line (`PhoneProtocol.swift`, in Core and linked into
`noon-phone/NoonPhoneKit`). Lines longer than 1 MiB close the connection. A side
ignores messages it doesn't know, and any line before the first JSON one (a
login shell's greeting, for example).

| From | Message | Fields | Meaning |
| --- | --- | --- | --- |
| phone | `pair` | `secret` | PH9: to the gateway, before `hello`, until the Mac accepts the code (the gateway section). The app never sees it. |
| phone | `hello` | `version`, `device` | First message. A different version is refused with an `error` that says which side to update. |
| phone | `open` | `id`, `cols`, `rows` | Shows the task's terminal. The PTY takes this size, then its history and live output follow. |
| phone | `input` | `id`, base64 `data` | Bytes for the agent, sent on in order, 4096 at a time (`session.input`). Only for an open terminal. |
| phone | `resize` | `id`, `cols`, `rows` | The phone's terminal changed size (1–500). |
| phone | `close` | `id` | Leaves the terminal. Its PTY returns to the Mac's size. |
| phone | `rekey` | `key` | SSH-era: the phone's own `ssh-ed25519` public key, on its first connection. Since PH8 always refused (every SSH-era phone is already paired). |
| phone | `relay_heard` | `url` | PH8: the phone took the Mac's new relay. Only phones that answer within 3 s keep their pairing across the change. |
| phone | `ping` | | Every 10 s. The Mac closes a connection it hasn't heard from in 30 s, which lets go of the terminal's size. |
| Mac | `paired` | | PH9: from the gateway, the code was accepted; the phone dials with its key alone from now on. |
| Mac | `welcome` | `version`, `mac` | The phone is paired and greeted. |
| Mac | `rekeyed` | | The phone's own key replaced the code's. |
| Mac | `tasks` | `tasks` | The Agents list's tasks, sent whenever they change (checked each second). Waiting first, then working, then running, then ended. |
| Mac | `output` | `id`, base64 `data` | What the terminal printed, at most 256 KiB a message. |
| Mac | `ended` | `id`, optional `message` | The task ended, or its computer can't be reached. |
| Mac | `error` | `message` | Shown to the user. A refusal closes the connection after it. |
| Mac | `ping` | | Every 10 s. The phone treats 25 s without a byte as a dead link and reconnects. |
| Mac | `relay` | `url` | PH8: the relay changed. The phone dials it from now on, and answers `relay_heard`. |

A task in the list carries `id`, `title` (`SessionRecord.headline`),
`project`, `computer` ("This Mac" or the host's name), `agent`, `status`
(`SessionRecord.statusLabel`), `waiting`, `working` and `running`.

## The terminal's size

As with tmux's newest client, the phone sets the size while it has a task open:

- `open` holds the size (`TerminalRegistry.holdSize`): the Mac's view of that
  task sends no size of its own, then the PTY is resized to the phone's.
- `close`, the task ending, or the connection closing releases the hold. When
  no phone holds it, the Mac's view sends its own size again.
- A connection that goes quiet for 30 s (the phone left coverage, or iOS
  suspended it) is closed, and so is an older connection of a phone that
  connects again, so a lost phone doesn't keep the size.
- Holds are counted, so two phones on one task release it only when both leave.

The phone's emulator doesn't answer terminal queries while it replays output.
The Mac's view of the task gives those answers.

## The iPhone app

- `noon-phone/link`'s library, built by `scripts/build-noon-link-xcframework.sh`
  into `noon-phone/NoonPhoneKit/NoonLinkFFI.xcframework` (not in Git; the
  iPhone, the Apple Silicon simulator and the Mac, release builds). **Run it
  before building the package or the app**, and again after changing the
  crate. It needs Rust's iOS targets (`rustup target add aarch64-apple-ios
  aarch64-apple-ios-sim`) and says so when they're missing.
- `noon-phone/NoonPhoneKit`: a Swift package for iOS 17 and macOS 14.
  - `NoonLink`: the C API (`noon_link.h`) in Swift: a connection, a reader
    thread, writes in order, the route (direct or relay), and the Mac's words
    when its gateway closes with a code (`noon_link_close_reason`).
  - `NoonClient`: dials the paired Mac, presents the code's secret until it's
    accepted, follows a relay change, reconnects with backoff (1, 2, 4, 8,
    15 s), replays the open terminal after a reconnect, and shows why it
    can't connect (the Mac's words, or "Can't reach <Mac>").
  - `noon-phone-probe`: a command-line phone for checks
    (`noon-phone-probe <link> --key <file> [--pair] [--open <id> --input <text>]`).
- `noon-phone/NoonPhone.xcodeproj`: the app, `dev.thenoonlight.noon`, signed
  automatically with the team. It has three screens: Pair, Tasks and Terminal.
  The Terminal screen uses SwiftTerm's iOS view from `Terminal/vendor/SwiftTerm`.
- It connects while it's on screen and lets go in the background. Notifications
  while it's closed need a push service and are out of scope.

Build and install on a connected iPhone:

```sh
scripts/build-noon-link-xcframework.sh
xcodebuild -project noon-phone/NoonPhone.xcodeproj -scheme NoonPhone -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/noon-phone -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> build/noon-phone/Build/Products/Debug-iphoneos/Noon.app
```

Or open the project in Xcode, choose your iPhone, and Run.

## What you need

- **Noon open on the Mac**, and the Mac awake. The phone says "Can't reach
  <Mac>" when nothing answers, and the Mac's words when Noon there turns it
  away.
- **A network that lets HTTPS out** on both, for the relay; a direct path is
  used when one exists.
- **Nothing else:** no Remote Login, no Tailscale, no account.

## Checks

- `swift test --package-path Core --filter Phone`: the protocol, the key file,
  the socket and the relay.
- `swift test --package-path Terminal --filter aPhoneHold`: the size hold.
- `scripts/test_phone_link.sh` (in `verify.sh fast`): the whole path on this
  Mac, through the real gateway and two relays on 127.0.0.1; nothing reaches
  the internet or your own data:
  - `PhoneLinkEndToEndTests` (Core, with noon-link's `phone_pair` stand-in):
    `PhoneLinkController` pairs, reconnects, refuses the spent code, survives
    Noon restarting, moves to another relay with a connected phone told and
    an absent one paired again, refuses a pairing closed unused, and removes
    the phone;
  - `PhoneProbeTests` (Core, with `noon-phone-probe`): pairing, the task
    list, a terminal and typing through Core's relay; a removed phone, a
    spent code and a forgotten phone each refused with words; a relay change
    answered;
  - `NoonClientTests` (NoonPhoneKit): the app's client pairs, lists, relays a
    terminal and comes back with a clean screen after a drop, follows the Mac
    to a new relay, and shows the Mac's words when removed, when the code is
    spent and when Noon isn't ready.
- `cargo test --manifest-path noon-phone/link/Cargo.toml`: the gateway's
  own tests, `--pick-relay` included.
- `scripts/render_screens.sh --only settings-iphone,iphone-relay,iphone-preparing,iphone-pair,iphone-paired`.

## Not yet

- Hands-on acceptance on a phone (UI_ACCEPTANCE_CHECKLIST.md, "Noon for iPhone").
- TestFlight or the App Store (PH14), and the app's third-party notices for
  that distribution (noon-link's crates for iOS, SwiftTerm).
- Starting, stopping or merging tasks from the phone, and the map.
