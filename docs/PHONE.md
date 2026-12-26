# Noon for iPhone

Noon for iPhone shows the tasks Noon has open on your Mac. Open one to watch
its terminal live and type to its agent, from any network. It's the user's
request of December 17, 2026 (PH1–PH5); since PH9 it needs nothing else
installed on either device: no Tailscale, no Remote Login, no port forwarding,
no account (the phone anywhere sprint, the user's
request of December 18).

It isn't on the App Store or TestFlight yet. Build it from
`noon-phone/NoonPhone.xcodeproj` (below).

## How it reaches the Mac

```text
iPhone ──NoonLink (iroh: direct, or through a relay)────> noon-phone-gateway ──> phone-<id>.sock
                                                                                      │
                          Noon.app: PhoneBridge ─ PhoneRelay ─ RuntimeClient ─ atlas-runtime
```

- **Dialled by key, not by address.** The phone dials the Mac's endpoint ID
  (its public key) with its own key, over QUIC, through `noon-phone/link`
  (iroh). It goes directly when the two can reach each other (the same Wi-Fi,
  or through NAT), and otherwise through a relay the Mac keeps a connection
  to, over HTTPS: its main one, or its spare when that fails (PH23). A relay
  passes encrypted packets it can't read; only the holder of the Mac's key can
  answer. Both ends stay connected to the relay they met at even when the
  traffic goes directly (it's how they find each other), so it sees both IP
  addresses, both endpoint IDs and when they connect.
- **No port to forward.** The gateway's only network sockets are iroh's UDP
  sockets (one for each relay it keeps, the main one's on the same port each time,
  PH21), for direct paths; strangers are refused
  (below). The Mac's gateway is built with iroh's port
  mapping (`--features portmapper`): while it runs it asks the router, by
  UPnP, NAT-PMP or PCP, to map that UDP port, so direct paths are likelier
  (Help's privacy section says so). The gateway joins each phone's stream to a Unix
  socket the Mac app serves for that phone, `phone-<id>.sock`, in its data
  folder (mode 0600 in the 0700 folder, peers of another user refused), only
  while that phone is paired.
- **The Mac app relays, not the runtime.** The runtime takes one client at a
  time (PROTOCOL.md, "Connections"), and that client is the app. The app holds
  every computer's connection, so the phone also sees the tasks on SSH hosts.
- **Phones paired over SSH (PH1–PH5) are gone** (PH10). Such a Noon gave each
  phone a line in `~/.ssh/authorized_keys` ending in `noon-iphone:<id>`, whose
  forced command (`/usr/bin/nc -U '<data>/phone-<id>.sock'`) joined the
  phone's key to its socket. At each start Noon removes the lines that lead to
  its own data folder (a Debug build's own data, not the app's), keeps every
  other line byte for byte (written beside the file and renamed over it,
  through a symlink to its target), and writes nothing when there are none
  (`PhoneSSHCleanup`). Their rows in `phones-v1.json` are dropped when it's
  read, so such a phone pairs again.

## The gateway (PH7; the app runs it since PH8)

The phone anywhere sprint replaces sshd and the
forced command with `noon-phone-gateway` (`noon-phone/link/src/gateway.rs`).
It's embedded beside `atlas-runtime` by the "Build and embed phone gateway"
phase (`scripts/build-phone-gateway.sh`), and run by Core's `PhoneGateway`.

- **Its options:** `--data <folder>` (Noon's data folder) and
  `--relay <url>`, once for each relay it keeps, the main one first (one to four;
  `https://<name>/?token=<token>` for a relay that lets in only clients with that token, as `deploy/relay/`'s
  does: noon-link's `Relay` sends it as `Authorization: Bearer`, and the
  string with it travels unchanged in `ready`, the code and `relay`). Noon
  itself passes the tokens in `NOON_RELAY_TOKEN`, `NOON_RELAY_TOKEN_2` and so on, and the
  addresses alone in `--relay`: any account on the Mac can read a process's arguments, while
  its environment is shown only to its own user. For tests only: `--relay-root <der>`
  and `--relay-only`.
- **Measuring the relays:** `--pick-relay [--relay <url>]…` calls them all at once
  with a throwaway key, prints `{"type":"relays","urls":["…","…"]}` with the nearest two
  that answer (or the one that does; n0's public relays when none is given) and exits;
  after 15 s with no answer it fails with "none of the relays answered".
- **Two relays are two endpoints** (PH23): iroh keeps one home relay per endpoint, so the
  gateway runs one for each relay, all with the Mac's key. A phone therefore dials one
  relay at a time: a dial that named both failed about one time in six when either was down.
  An endpoint for a spare that can't be opened is left out, with an `error`.
- **Its key:** `<data>/phone-link.key`, 32 bytes, mode 0600.
  - It's made on the first start, written whole and then linked into
    place, and never replaced.
  - A key file of the wrong size, or open to others, stops the gateway.
  - The key's public half is the Mac's endpoint ID.
- **Its lifetime:** it exits when its standard input closes, so Noon quitting
  or being killed ends it. On that close (PH12) it stops taking connections
  and gives each phone whose app socket already ended up to 1 s to read
  the rest (Noon's last `bye`), then closes its endpoint. `PhoneGateway` starts it again after an unasked
  exit (1, 2, 4, 8, 15, then 30 s) and repeats the allowed phones and the
  open pairings. A pairing that was used is forgotten at once, so it is never
  repeated, and its phone joins the allowed list. A stop followed by a start
  waits for the old gateway to exit. Pairings expire on a clock that keeps
  counting while the Mac sleeps. A gateway that exits with an error passes
  its stderr's last line to the app. It listens on the same UDP port each time (one
  its key names, `own_port`; another if that's taken), so the addresses in a phone's
  pairing code stay right when it starts again (PH21).

From the app, one JSON object a line on its standard input:

| Command | Fields | Meaning |
| --- | --- | --- |
| `allow` | `phones`: endpoint ID → phone ID | The phones let in. Until the first one, a phone is told Noon isn't ready, never that it isn't paired (PH18). It replaces the list, and closes the connections of a phone left out. |
| `pairing` | `phone`, `secret` (32 bytes, base64), `expires_ms` | The endpoint that first presents `secret` becomes `phone`. It's spent on use and never lasts over 15 minutes. |
| `cancel_pairing` | `phone` | |
| `status` | | Answered with `alive` (PH21). |

To the app, on its standard output:

| Event | Fields | Meaning |
| --- | --- | --- |
| `ready` | `id`, `relay`, `addrs`, `online`, `relays` | Bound, and again whenever these change. `relay` is the main one; `relays` says of each (`url`) whether it's connected to it (`online`), and `online` whether it is to any (the first `ready` waits up to 15 s for that). |
| `paired` | `phone`, `endpoint` | A phone presented an open pairing's secret. |
| `error` | `message` | A command it refused. Nothing changed. |
| `alive` | | It still works (PH21). |

A phone ID is 1–32 lowercase letters and digits: it names
`<data>/phone-<id>.sock`. macOS takes at most 103 bytes of socket path, which
a long home folder's name passes (PH17), so neither end names the whole path:
the gateway works in the data folder, and `PhoneSocketServer` binds a long one
through a link to the folder in a private `/tmp` folder it removes at once.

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
  come first as a protocol line, `{"type":"error","message":"…","code":N}`,
  and the stream ends. The gateway closes with the code only after the phone has
  closed, or after 5 s. The codes:
  - 1: not paired;
  - 2: the pairing code was used or expired;
  - 3: Noon isn't ready (the phone's socket isn't served, or too many unknown
    phones are connecting at once);
  - 4: removed in Settings (sent at once, with no line).

  Noon itself ends a connection the same way, with 1 and 4, and 5 (update the
  phone's app) or 6 (update Noon on the Mac). A Mac on 0.6.0 sends no code;
  the phone knows its fixed words (`PhoneRefusal`). A phone turned away while
  it's still dialling hears the same (`noon_link_last_refusal`).
- **Each side's end reaches the other, as with `nc -U`.** When the phone
  stops sending, the app's socket is half-closed. When the app closes, the
  stream is finished, and the phone has 5 s to read the rest and close.
- **A stranger is refused** whenever no pairing is open, whatever it says: after its first
  line it hears why on its own stream (a connection's closing words go out once, on one
  path, and a phone that missed them would dial for ever; PH24). While one is open, at most
  64 unknown endpoints are heard at once, for 5 s each. Those turned away have 64 places of
  their own, so they can't keep out a phone with a code, and 5 s to take the words, however
  little they read; any more are closed at once with the code.
- **A phone gets one stream** (the protocol's) and small receive windows
  (256 KiB a stream, 512 KiB a connection). The phone's own are the same, and at
  most 512 KiB waits in the gateway for a slow one (PH19).

## Pairing

**Version 3 (PH8), over iroh.** Core's `PhoneLinkController` holds the
paired phones (`phones-v1.json`) and the relays (`phone-link-v1.json`), and
runs the gateway while a phone is paired over iroh or a pairing is being set
up. **It never saves over a list it couldn't read** (PH17): Settings says so,
nothing can be paired or changed meanwhile, and it's read again every 5 s. A
file whose text is damaged is copied to `<name>-damaged-<time>.json` first and
the rows that can be read are kept; phones whose relay was lost with it must
pair again. No older copy is restored: it could bring back a removed phone.
The app's `PhoneBridge` serves each listed phone's socket.

1. Settings → iPhone → **Pair iPhone…**. The sheet reads "Getting ready…"
   while Noon settles the relays and starts the gateway:
   - the user's own, when they chose them;
   - else the ones it has, while any phone depends on them;
   - else the nearest that answer of Noon's two default relays, measured with
     `--pick-relay`. Noon operates them on separate hosts
     (`relay.thenoonlight.com` and `relay2.thenoonlight.com`).
2. The QR code is `noon://pair#<base64url JSON>`. The JSON
   (`PhoneLinkPairing`) holds:
   - `v`: 3;
   - the phone's ID and the Mac's name;
   - `endpoint`: the Mac's endpoint ID (64 hex digits);
   - `relay` and `spare`: the Mac's relays, whether or not it reaches them
     at that moment (`spare` only when there is one; a phone from before PH23
     ignores it, and is told again as it connects);
   - `addrs`: the Mac's direct addresses, for the same network;
   - `secret`: 32 random bytes, base64.

   **It carries no key.** The phone makes its own before it dials.

   PH22: the phone also reads `https://thenoonlight.com/pair#<the same>`, which leads
   somewhere on a phone without the app; browsers don't send what follows the `#`.
   The Mac doesn't show it until that page is there.
3. **The code works once, for 10 minutes.** The first endpoint to present
   the secret becomes that phone (the gateway's `paired`), and the sheet says
   so. Another phone presenting it afterwards is refused, as is any phone
   after the sheet closes, the 10 minutes pass or Noon quits. A phone paired
   again replaces its own row.

**Remove** forgets the phone: the gateway drops it at once, and the gateway
itself stops with the last phone.

**The relays** (PH23; Settings → iPhone → Reaching this Mac → Change…): the user's
own (`https://` and a name, then `?token=<token>` if it wants one: 1–256 letters, digits
and `-._~`), with a spare if they have one, or Noon's default two. Settings shows only
their names. [deploy/relay/](../deploy/relay/README.md) has everything to run one.

**A phone isn't lost because a relay changed**, as long as the old one runs until the phone
has heard. The Mac keeps, for each phone, the relays it may dial (`PairedPhone.dials`:
those it last said it has, then those it was sent since and hasn't answered), and the
gateway keeps a connection to the main relay, the spare, and all of those
(`PhoneLinkBook.gatewayRelays`):

- a change starts the gateway on the new relays beside the old ones. Phones are told
  (`relay`) only once it reached the new main one, connected ones then, the others as they
  connect: a mistyped address, or a relay not running yet, never replaces one that works.
  Settings meanwhile reads "Reachable through the old relay";
- a phone answers with what it kept (`relay_heard`); a lost answer costs nothing, since
  the Mac then stays where the phone could be;
- a relay no phone needs any more is let go of once no phone is connected;
- the gateway keeps four relays at most, one for each phone before two for any: a phone away
  through several changes, for which there's no more room, is marked "pair it again".

**A new token is the exception**, because a relay takes only one: the gateway uses either
the old one or the new. The phones connected at the change are told first, and have 3 s to
answer. One that was away still has the old token: it finds the Mac only on its network or
through the spare, and is told there; Settings says so on its row (`isLost`).

A relay is known by its address without the token, in lower case and without a default port
(`PhoneRelays.address`). One that is still spelled two ways (`127.1`) is one to the
gateway, which says each back as it was named.

The choice is saved with the relays it leads to: a change that fails (no default relay
answers) leaves the old ones in force, and says why. A pairing waits for a change in
progress, and a change ends an open pairing (its sheet then says it couldn't pair). On its
default relays, Noon looks for others by itself when fewer than two have worked for ten
minutes (a Mac paired before PH23 has no spare; a relay may be gone for good): what works
stays, and the nearest that answer join it.

When an upgrade supplies a different pair of default relay addresses (AS2), a Mac
with older defaults tries the new pair after ten minutes, while no phone is connected
and no pairing is open. It switches once both new relays answer and the gateway
can keep all retained routes that a paired phone might still dial, including from
unacknowledged updates. If a phone paired with a spare and has yet to say which
relays it kept, the Mac waits. Settings choices for custom relays take precedence.

**On the phone (PH9).** The app reads only version 3 codes (`PairingCode`):
a version 2 code says it's from an older Noon on the Mac. It keeps the
pairing (`SavedPairing`: the code, the relays it dials now, whether the
secret was spent) and its own key (32 bytes, made once and kept across
pairings) in its Keychain, on that device only. It presents the secret
until the Mac accepts it, then its key alone. A code that comes as a link (the
system camera, a message) asks first: anyone can send one. And **the phone stays paired with its Mac until the new
one accepts** (PH17): turned away, it goes back to it and says why; while the
new one can't be reached, "Go Back to <Mac>" does. The first Mac's
notifications stop meanwhile (it can only be told as the phone leaves), and
are asked for again on the way back. The Keychain saying
"nothing there" and not answering (before the first unlock after a restart)
are different (`PairingStore`): the second never makes a new key or shows the
phone as unpaired, and items are updated in place. A `relay` message is kept before it's answered, so a
change the Mac counted survives the app being closed.

**A phone dials the main relay first, and the spare too when that takes over 2.5 s or
fails** (PH23, `NoonLink.connect(relays:)`): the first to get through is the connection,
the other is dropped. Only the main dial also tries the Mac's addresses. On a relay it has
lost (looked at every 5 s), the phone asks the Mac and dials anew after 2.5 s without an
answer; a relay lost on the Mac's side only is noticed by the 25 s of silence, or by
typing. Measured with the relay in use stopped (`testEitherRelayMayGo`): back after 10 s.

## Staying reachable (PH12)

**On the Mac**, Settings → iPhone's "Reaching this Mac" section says
whether a phone can reach it from anywhere: "Reachable from anywhere" while the
gateway is connected to its main relay or the spare, "Reachable through the old relay" when
only to one kept for the phones that know no other, "Not reachable from other networks" when it isn't
to any (a phone on the same network may still connect directly to the addresses in
its code), with the relays' names below and which of them can't be reached.

**Keep this Mac awake while it's plugged in** (on by default; the
`phoneKeepAwake` default): while an iPhone is paired and the Mac runs on
power, Noon holds an idle-sleep assertion
(`kIOPMAssertPreventUserIdleSystemSleep`, `PhoneKeepAwake`), checked again
every 10 s, so a Mac left alone stays reachable. The display still sleeps;
closing the lid or choosing Sleep still sleeps the Mac. On battery the
assertion is given back, and the setting's note says it waits for power.

**Noon looks after its side by itself** (PH21, `PhoneUpkeep.swift`; looked at
every 10 s while a phone is paired):

- a phone's socket that couldn't be made, or whose file is gone from the data
  folder, is made again; Settings says what's wrong meanwhile;
- a gateway away from every relay for a minute while the Mac has a network, or for
  20 s in the minute after waking, is started again (`PhoneGateway.restart`), told the
  same phones and pairings; so is one that no longer answers `status`. If that doesn't
  help (the relay itself is down), each wait is twice the last, to 15 minutes. Never
  under a connected phone, nor while a pairing code is on screen;
- while a phone is connected or waits for notifications, macOS is asked not to slow
  Noon down with its windows out of sight (App Nap), on battery too
  (`userInitiatedAllowingIdleSystemSleep`: the Mac sleeps as it would).

**Open Noon when you log in** (off until chosen; offered after pairing and in
"Reaching this Mac"): a macOS login item (`SMAppService.mainApp`), so Noon is back
after a restart or a macOS update. macOS keeps the choice: Noon reads it again each
time it shows it, and says when System Settings must allow it first.

**Before the Mac goes away**, Noon tells each connected phone why: `bye`
with `sleep` when macOS announces sleep, `quit` when Noon closes (the
connection then closes once the line is written, or after 2 s). The gateway
waits up to 1 s for the app's sockets to end and the phones to read what
they carried (above), so a `bye` queued behind a busy terminal's
output on a slow link can be lost; the phone then says the Mac isn't
answering. When the Mac wakes with a phone's link still up (a short sleep),
it sends `back`, and the phone forgets the `bye`.

**On the phone**, when it can't reach the Mac it says which of these it
knows:

1. "This iPhone isn't connected to the internet." (no network path,
   `NWPathMonitor`);
2. "<Mac> went to sleep at 14:02." or "Noon was closed on <Mac> at 14:02."
   (the last `bye`, until `back` or the next `welcome`);
3. "Can't reach the relay <relay>." (after a failed dial, the phone's own
   endpoint couldn't reach the relay either: `noon_link_relay_connected`; with a
   spare, neither of them, and the main one is named);
4. "<Mac> isn't answering. It may be asleep or offline, or Noon may be
   closed there." (the relay answered, the Mac didn't, and it said nothing
   before going: a lost network, a power cut, a lid closed without the
   sleep announcement reaching the phone).

Automatic retries keep these words on screen; "Connecting…" shows on the
first try and on Reconnect.

**Copy Link** puts the link on this Mac's pasteboard only (not Universal
Clipboard), marked concealed and transient so clipboard managers don't keep
it. Anyone who sees the code before the phone uses it can pair; the sheet
says so.

## The protocol (version 2)

One JSON object a line (`PhoneProtocol.swift`, in Core and linked into
`noon-phone/NoonPhoneKit`). Lines longer than 1 MiB close the connection. A side
ignores messages it doesn't know, and any line before the first JSON one (a
login shell's greeting, for example).

**The version stays 2** (PH16). The two apps update separately, and Noon 0.6.0
and the first phone apps refuse any other number. Something new is a message or
a field an older side ignores; where a side must know that the other
understands it, it's named in `features` in `hello` and `welcome` (an older
side names none). The names: `typed`, `interrupted`, `flow`,
`pong`. A row of the task list
that can't be read costs that row, not the list.

| From | Message | Fields | Meaning |
| --- | --- | --- | --- |
| phone | `pair` | `secret` | PH9: to the gateway, before `hello`, until the Mac accepts the code (the gateway section). The app never sees it. |
| phone | `hello` | `version`, `device`, optional `features` | First message. A different version is refused with an `error` that says which side to update. |
| phone | `open` | `id`, `cols`, `rows`, optional `take`, `seq`, `plus`, `redraw` | Shows the task's terminal. The PTY takes this size, then its history and live output follow. PH15: with `take` false (a reconnection of a phone that didn't have the size) it doesn't, if the Mac or another phone shows the task. PH19: with `seq`, `plus` and `redraw` (an `output`'s), only what came after it. |
| phone | `got` | `n` | PH19: the phone drew every `output` up to `n`. |
| phone | `input` | `id`, base64 `data`, optional `n` | Bytes for the agent, sent on in order, 4096 at a time (`session.input`). Only for an open terminal. PH18: `n` numbers it, for a Mac that names `typed`. |
| phone | `resize` | `id`, `cols`, `rows` | The phone's terminal changed size (1–500), or its user asked for its size: the PTY takes it. |
| phone | `close` | `id` | Leaves the terminal, and gives up its size. |
| phone | `relay_heard` | `url`, optional `spare` | PH8, PH23: the relays the phone kept from `relay` and dials from now on. Until it answers, the Mac also stays where the phone can find it. (Noon 0.6.0's phone names no `spare`.) |
| phone | `push` | base64 `key`, `sandbox`, optional `alert`, `start`, `card`, `since`, `install` | PN1: the notifications the phone wants, whole each time (after every `welcome`, and on a change). No token at all: none, and the Mac forgets the key. |
| phone | `ping` | | Every 10 s, and to ask whether the link still works (PH20): a Mac that names `pong` answers with its own `ping` at once. The Mac closes a connection it hasn't heard from in 30 s, which lets go of the terminal's size. |
| Mac | `paired` | | PH9: from the gateway, the code was accepted; the phone dials with its key alone from now on. |
| Mac | `welcome` | `version`, `mac`, optional `features` | The phone is paired and greeted. |
| Mac | `tasks` | `tasks` | The Agents list's tasks, sent whenever they change (checked each second). Waiting first, then working, then running, then ended. |
| Mac | `output` | `id`, base64 `data`, optional `n`, `seq`, `plus`, `redraw`, `fresh`, `more` | What the terminal printed, at most 32 KiB a message (0.6.0: 256 KiB). PH19, to a phone that names `flow`: its number, where it ends (the runtime's `seq`, and `plus` bytes of the chunk after it), `redraw` while the agent has yet to draw again what was skipped, and `fresh` when the screen must be cleared first, because what `open` asked to go on from is gone. Empty when nothing is new: the terminal is live. PH26: `more` while further output is there already; the first without it, after `open`, ends the history. |
| Mac | `size` | `id`, `cols`, `rows`, `yours` | PH15: the size the open task's terminal has now, and whether it's this phone's; sent when either changes. |
| Mac | `ended` | `id`, optional `message` | The task ended or is gone from Noon. (0.6.0 also said it when the terminal couldn't be read once.) |
| Mac | `interrupted` | `id`, optional `message` | PH18, to a phone that names it: the task's terminal can't be read right now, and why; Noon keeps trying. Without `message`: it's over, and the output goes on where it was. |
| Mac | `typed` | `id`, `n`, optional `problem`, `unsure` | PH18: everything typed up to `n` reached the agent, or (`problem`) the last of it didn't; with `unsure`, it may not have (the runtime went away with it). A runtime that only answers late counts as reached: it applies input in order. |
| Mac | `error` | `message`, optional `code` | A refusal, which closes the connection after it, with its `code` (PH17); or, to a phone that sends no `n`, typing that didn't arrive. |
| Mac | `push_heard` | | PN1: the Mac kept the phone's `push`. A Mac from before PN1 never answers, and the phone says to update it. |
| Mac | `ping` | | Every 10 s. The phone treats 25 s without a byte as a dead link and reconnects. |
| Mac | `relay` | `url`, optional `spare` | PH8, PH23: the Mac's relays, after `welcome` and on a change, to a phone that dials others, once the Mac reached the main one. It dials these from now on, and answers `relay_heard`. |
| Mac | `bye` | `reason` | PH12: the Mac is going away, `sleep` (it's about to sleep) or `quit` (Noon is closing; the connection ends after it). The phone keeps the reason and its time, and shows them once it can't reach the Mac. An unknown reason is ignored. |
| Mac | `back` | | PH12: the Mac woke with this connection still up; the phone forgets the `bye` before it. |

A task in the list carries `id`, `title` (`SessionRecord.headline`),
`project`, `computer` ("This Mac" or the host's name), `agent`, `status`
(`SessionRecord.statusLabel`), `waiting`, `working` and `running`.

### What the phone says of the open terminal (PH18)

`NoonClient.openTerminal` (`OpenTerminal`) is what the Terminal screen shows:

- **Not live, and why:** a bar over the terminal while the connection is down or
  the Mac says `interrupted`. The screen dims and takes no typing: nothing is
  typed ahead.
- **Typing that failed or may not have arrived** is said in a bar until it's
  dismissed or later typing arrives, 5 s after it went up at the earliest: someone
  typing on through a short gap must see it. If the link drops before the Mac's `typed`,
  it reads "Your last typing may not have arrived. Check the screen before
  typing it again." It's never sent again by itself: a late "y" could answer a
  different question. Scrolling, and arrow keys, which look the same, aren't
  told. As the app leaves the screen, it waits up to 2 s for what was typed.
- **Ended:** opened again by itself once the task runs again.
- **Not paired any more** (removed on the Mac, or the code expired): the phone
  stops dialling and offers Pair Again. One answer settles it when the Mac said
  "removed" or had welcomed the connection; otherwise two in a row do, since a
  Mac just starting could give one. It's kept with the pairing, because a Mac
  with no phone left stops its gateway and answers nothing. Opening the app asks
  once more.

A phone that doesn't name `interrupted` is told `ended`, with the reason, after
about 10 s without its terminal. A size the phone set while the terminal couldn't
be read is applied once it can be.

With Noon 0.6.0 on the Mac, `ended` with a reason while the list has the task
running counts as an interruption, and nothing is claimed about typing except
what its `error` says.

### Opening a task in one step (PH26)

A task's history, and what the agent draws again for the phone's size, aren't seen going
by (`TerminalSession` has the rules, `TerminalStage` the cover):

- **One size.** The terminal is opened once the screen gave the view its size and that
  held still for 0.1 s; a later size (the keyboard, turning, the text's size) is told
  once it held still for 0.15 s. The bar that says the connection is down lies over the
  terminal, so it changes no size.
- **A cover until it's ready:** nothing, with a spinner after 0.4 s, or, for a task that
  was on screen before (back in the app, or after a lost link), its last picture. The
  terminal is fed under it, history and all.
- **It goes** once the history is through (`more`) and nothing came for 0.3 s, which gives
  the agent time to draw again; 1.2 s after the history however much still comes; 5 s
  after the first output on a network too slow for the history, the rest of which then
  scrolls by; 5 s after opening when nothing comes at all (the task's computer is away);
  and at once when something is typed, an arrow key too. It takes the touches: a tap would
  reach a screen nobody sees.
- **A Mac from before PH26** doesn't say `more`: the first output counts as the end of
  the history, so a long one may still scroll after 1.2 s.

### A slow network (PH19)

A phone may take less than an agent prints, and what waits in front of a key's
answer is the delay the user feels. So the Mac sends no more than the phone keeps
up with (`PhoneOutput.swift` has the rules, `PhoneRelay` runs them):

- **The phone confirms what it drew** (`got`). The Mac keeps what isn't confirmed,
  wherever it waits, to what the way there and back holds and under half a second
  more: 16 KiB to 512 KiB, growing while a full window waits under 0.1 s and
  shrinking past 0.3 s. The way's own time isn't waiting: a satellite's 0.6 s, or
  another continent's, is measured with a small message sent alone, again every
  10 s of steady output. The phone reads no more than 256 KiB ahead of what it draws.
- **Far behind, it goes to the newest output:** past 20 s (a slow computer's own
  time isn't counted); past 3 s once something
  is typed; and at once at each key where the output is known to outrun the
  phone. The rest is left out: the phone's own scrollback has a gap there, the
  Mac's and the task's history don't. The modes the missing part set (the
  alternate screen, the mouse) are kept, each as it was last. Colours and
  characters start plain. The agent is asked to draw its screen again (a row less,
  and back) while the terminal has the phone's size: once the phone keeps up, or
  after 3 s, at most every 30 s. When some of what it prints for that is skipped
  too, it's asked again, three times in a row at most: an agent that prints its whole
  conversation each time ends it with the newest screen, and that's enough. Until it
  has drawn, each `output` says so (`redraw`), and the phone gives that back in `open`:
  a link lost meanwhile doesn't leave a wrong screen.
- **No newest output to reach** (an agent printing as fast as it can be read, a far
  computer): the phone gets the end of what each second reads.
- **Back after a lost link,** the phone asks for what came after its screen's end
  (`open`'s `seq` and `plus`), and nothing is cleared. The runtime keeps a task's
  newest 1 MiB; past that the phone gets what's left, on a clean screen, and
  the agent is asked to draw again.
- **Lost isn't left:** a phone whose link dropped keeps its size for 30 s, so the
  agent doesn't redraw twice for a tunnel; back on a new connection, that one takes
  the old one's place. Leaving the app says `close` first, and the Mac has its size
  back at once. A phone from before PH19 says nothing, so it counts as gone.
- **A phone from before PH19** is only held to what its connection takes: up to
  about a megabyte waits before a key's answer.

Measured at 1 Mbit/s with 100 ms there and back, through a relay
(`PhoneSlowNetworkTests`): with an agent printing 2 MB a second, sixteen times what
the network takes, as plain lines or as frames drawn one by one, a key shows after
0.3–0.85 s, half of them within 0.55 s (the first after 1.6 s), on one connection, the gateway and the phone at a steady memory; with 60 KB a second,
nothing is skipped and a key shows after 0.13–0.43 s. A task's 1 MB history comes whole with 0.6 s there and back
(`PhoneDelayTests`, a network within the test).

### Another network (PH20)

- **iOS says the network changed** (`NetworkPath`; the reports of one change are
  taken as one, 0.2 s after the last). With a link, the phone asks the Mac
  (`ping`) and dials again when nothing at all is heard for 2.5 s: iroh may have
  moved the link, or it's dead and nothing says so. With no link, it dials now,
  not when the next try is due, and gives up a dial begun before the change
  (`noon_link_cancel`).
- **Typing into a link that has been quiet for 3 s** asks too, with 5 s to answer.
- Noon 0.6.0 doesn't answer, but pings every 10 s: it gets 15 s.
- With no word from iOS and nothing typed, the 25 s of silence still decide.

Measured through a relay with 60 ms there and back (`NoonClientReturnTests`, 20
returns): from the network's return until a key typed shows on the screen, 0.1 s
where the link lived, 0.5–0.7 s where the phone was already dialling, and 3.1 s
where the old link was dead and still looked alive.

## The terminal's size

A task's PTY has one size, so with the task open on both devices the one you
use last sets it, as tmux's `window-size latest` does (PH15;
`TerminalSizeBook` in Core has the rules, `TerminalRegistry` keeps the book).
The phone shows the Mac's grid whole, scaled down if it must be, and never cut
off. The Mac shows no phone screen, which would be a narrow column in a wide
pane: a notice stands in the terminal's place (`TerminalPhoneNotice`).

- **The phone takes it** by opening the task, typing in it, turning the
  phone, or "Use iPhone Size" (`open`, `input`, `resize`). The Mac's view of
  the task sends no size of its own, its emulator takes the phone's grid out
  of sight, and the notice says "Open on <phone>" with "Use on This Mac".
- **The Mac takes it back** when you click the notice or press a key on it (the
  key isn't sent: the agent's screen can't be seen), or open the
  task there (its row, the map, a notification). The phone is told (`size`), draws the
  Mac's grid scaled to fit, and offers "Use iPhone Size".
- **The mouse moving or scrolling** over a program that watches it isn't
  typing, on either device (`TerminalInput.isReport`).
- **A device that stops showing the task gives the size up:** the Mac
  showing another task gives it to the phone; `close`, the task ending or the
  phone's connection closing (30 s later if it was lost, PH19) gives it to the
  phone used before, else to the Mac. A connection that goes quiet for 30 s (the phone left coverage, or iOS
  suspended it, or the app was killed without closing) is closed
  (`PhoneRelay.letGoIfQuiet`, which PhoneBridge applies each second), and so
  is an older connection of a phone that connects again.
- **Coming back after a lost connection** the phone takes the size only if it
  had it before (`open`'s `take`).
- **Older versions:** a phone app from before PH15 ignores `size`, so while
  the Mac has the size its screen is drawn for the Mac's until you type on
  it. An older Mac never sends `size`, and the phone has it while the task is
  open, as before.

The phone's emulator doesn't answer terminal queries while it replays output.
The Mac's view of the task gives those answers.

## Privacy mode

Noon covers its windows as soon as they become inactive so the app switcher
doesn’t show a terminal, a task list or a pairing code. This is always on.

The task list’s **… → Privacy Mode** has two independent switches. Both start
off and stay on this device across changes of Mac.

- **Require Face ID** uses device authentication, with Touch ID on supported
  devices and the device passcode as a fallback. Changing the switch also
  requires authentication. On launch or return from the background, the task
  list, terminal and pairing prompts wait for a successful unlock. Cancelling
  leaves **Unlock Noon** available. A system prompt or Control Center alone
  doesn’t trigger another unlock. The Mac’s agents keep running.
- **Hide names** clears delivered Noon alerts and replaces the current live
  card. The Lock Screen and Dynamic Island show counts and activity only,
  such as “2 agents need your attention”. An ordinary alert concerns one
  task and keeps the push server’s generic wording, such as “An agent needs
  you.” Taps still open the task, after unlocking if required. Switch this
  on separately even if you’ve enabled Face ID.

The phone and its extensions read `noon-privacy.json` in the App Group.
When they can’t read the settings, the app waits for a retry and the
extensions omit details. The Mac’s setting for including titles still
controls what it sends inside the encrypted message.

## Notifications

PN1, off until turned on in the app. **One live card does everything** (PN2, the
user's request, December 22): a Live Activity on the Lock Screen and in the Dynamic
Island that says how many agents need you and what the others do, and that itself
lights the screen, sounds and opens large when an agent needs you, finishes or hits
an error. An ordinary alert comes only where the card can't tell it, never on top of
it. Two switches: **Alerts** (to be called at all) and **Live card**.

```text
Noon.app: PhonePushService ──HTTPS, sealed──> noon-push ──> Apple ──> iPhone
          (what the phone asked for: `push`)  relay.thenoonlight.com:8443
```

- **Why a server:** Apple takes notifications for the app only from the holder of
  its push key, which can't be in every copy of the Mac app. `noon-push`
  (`noon-phone/push`, set up by [deploy/push](../deploy/push/README.md)) holds it.
  Every Mac uses Noon's, whatever its relay (`PhonePushClient.defaultServer`).
- **What it can read:** nothing of the words. The phone makes a key, keeps it in
  a file on that device (`PhonePushKey`), and gives it to the Mac over their own link; the
  Mac seals each alert and card with it (ChaCha20-Poly1305, `PhonePushSeal`), and
  the phone's extensions open them. The server and Apple see the phone's token, a
  kind (alert or card; whether it calls you, and if for finished, needs you or error), the size, the time and a code
  that's the same for alerts about one task (`PhonePushSeal.collapse`), and the
  server the Mac's IP address. The server stores and logs none of it; its limits hold
  the address and the token in memory for some minutes (`limits.rs`). An alert that
  can't be opened shows fixed words ("An agent finished"), and such a card "Open Noon to
  see your agents".
- **Where the key is** (PN3): in the App Group `group.dev.thenoonlight.noon`, which the
  app and its two extensions share, readable from the phone's first unlock on and left
  out of backups. Not the Keychain: iOS refuses it (`errSecNotAvailable`) to the process
  that draws a live card, so the card could only say its fixed words. A key that's there
  but can't be read is never replaced. A phone from before PN3 makes a new one when Noon
  is next opened there; until it has reached the Mac, alerts and cards show fixed words.
- **When you're called** (`PhoneAlertQueue`) follows the rules of the Mac's own
  notifications. While you are at the Mac (Noon in front, the Mac used within the
  last minute) news waits; one whose task you open there is dropped. A task that's
  already open in front counts as seen only once the mouse or keyboard was used after
  its news came (`SeenOnMac`, PN3): with nobody there, the phone is told. While you're there, what ends makes
  no banner or badge for the task you're reading.
- **How** (`PhoneCardPlan.carries`, `PhonePushService.look`): each piece of news goes
  one way, for each phone.
  - By the card: an update, or a start, with `what`. With none on the phone yet the
    news starts one at once. Several at once call you once, for what matters most
    (needs you, then an error, then finished).
  - As an ordinary alert (the words of the Mac's own): Live card off, or not allowed
    by iOS; the card swiped away; Noon open on the phone (iOS shows no card over its
    own app; the card changes silently); a card the server or Apple refused. Those
    about one task replace each other.
  - Apple keeps one push for an app on a phone that's off, mostly the latest. So what
    calls you is kept 4 hours, and the card's silent changes and its end aren't kept
    (`keep_seconds`): the Mac sends the state again within 10 minutes (one of them urgent, which a
    phone asleep takes too), and the end every
    10 until Apple says that the card is gone.
  - A phone connected for less than 5 s doesn't count as open: iOS starts the closed app
    for a moment to give the Mac a card's token.
  - A card just started counts once the phone says that it's there; after 30 s without
    a word (Noon was force-quit there, or iOS refused the card) the news goes as an
    alert too, so that none is lost.
  - Alerts off, Live card on: the card stays silent.
  - What didn't get through is tried again after 2, 10 and 60 s, either way, while
    it's still true, unseen on the Mac and the newest about its task; the card's then
    goes as an alert.
- **What the card says with Hide names off** (`PhoneCard`, `PhoneCardView`): on red, the one agent
  that needs a response (or hit an error) by its title, with "Needs a response" or "Needs
  approval"; with more, "2 agents need a response"; else the same for who works ("Agent
  working" under its title, without a number; "3 agents working"), or that all are done.
  A number is said from two, in the Dynamic Island too, and a tap opens the task named
  largest. With titles off, one at work is "Agent working" alone. The Mac’s name comes next, followed by a bar
  with a piece for each agent, and up to three tasks by name, who needs you first, then
  what ended, then who works. A task that ended stays named until you open it on the
  Mac or it works again, an hour at most. iOS cuts a card taller than 160 points, so with
  larger text it names fewer; its text sizes are iOS's by number, so the off-screen
  renders on a Mac are as tall as on the phone.
- **The card's life** (`PhoneCardPlan`): the open app starts one, without the
  tasks' names until the Mac writes it (whether they show is the Mac's setting); closed, the Mac
  starts one once agents have worked for 20 s, or with the first news (iOS 17.2 or later). It follows
  what you do on the Mac (PN3): when who needs you, ended or works changes (one asks, you answer
  one or open one that finished; from PN5 also another agent that begins or stops) it changes
  urgently, at once or 5 s after the last change, without a sound, and is sent
  again 30 s, 2 and 5 minutes later, as Apple tries a silent change once and doesn't say whether
  the phone got it; so is the Mac's first word on a card, and the first one after a push that failed. Anything else (a new title) changes it at
  most every 5 s; and it's sent at least every 10 minutes
  (past 20 the phone says "Not updated lately"). A phone that connects gets it again at once
  (PN5), whatever it missed. Each push of a card is a line in the Mac's `Logs/runtime.log`: whether
  it was urgent, the counts and Apple's answer; no task, phone or key. It ends 10 minutes after every
  agent is done (or the last news), and a new one replaces it after Apple's limit of 8 hours. Swiped
  away, it doesn't return until the agents were all done and work again. iOS also takes it
  away with an update of the app: `install` then names another installation (left out once
  the user swiped the card away), and the Mac starts a new one (PN4).
- **Kept on the Mac** in `phone-push-v1.json` (0600, in the data folder): the key
  and tokens of each phone, forgotten with Remove, when both are turned off, and
  token by token as Apple says one is dead. Unpairing on the phone asks the Mac to
  stop, and makes a new key, so nothing a Mac out of reach still sends can be read.
- **When a card started while the app was closed,** iOS starts the app in the
  background; it connects just long enough to give the Mac the card's token
  (`NoonClient.deliverPush`), and opens no terminal.
- **The Mac must be awake with Noon open.** Asleep or closed, nothing is sent.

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
  - `OpenTerminal`: what the Terminal screen says (above).
  - `NoonClient`: dials the paired Mac, presents the code's secret until it's
    accepted, follows a relay change, reconnects with backoff (1, 2, 4, 8,
    15 s), replays the open terminal after a reconnect, and shows why it
    can't connect (the Mac's words, or the reasons in "Staying reachable").
  - `noon-phone-probe`: a command-line phone for checks
    (`noon-phone-probe <link> --key <file> [--pair] [--open <id> --input <text>]`).
- `noon-phone/NoonPhone.xcodeproj`: the app, `dev.thenoonlight.noon`, signed
  automatically with the team. It has three screens: Pair (its scanner is `ScanView`),
  Tasks and Terminal, whose rules are NoonPhoneKit's `TerminalSession`.
  The Terminal screen uses SwiftTerm's iOS view from `Terminal/vendor/SwiftTerm`,
  in a subclass (`PhoneTerminalView`):
  - A finger scrolls. An agent that draws the whole screen (the alternate screen
    or mouse reporting, as Claude Code's full-screen mode) keeps its own history,
    so a drag or flick is sent to it by the Mac's trackpad rules: a wheel report
    for each line, or arrow keys without mouse reporting. A drag there therefore
    doesn't select text. Anything else scrolls the phone's own 5,000 lines.
  - The keyboard key at the right of the bar above the keyboard hides the
    keyboard; tapping the terminal brings it back.
- It connects while it's on screen and lets go in the background, except for the
  moment a changed notification token needs to reach the Mac.
- Two extensions (PN1): `NoonCard` draws the live card, `NoonAlerts` opens an alert
  before it's shown. They link only `NoonPhonePush` (the seal, the card's look, the
  shared key), not the link. The app's ID needs Apple's Push Notifications
  capability, all three the App Group (a release stops without it), and each extension its own ID (`dev.thenoonlight.noon.card`,
  `.alerts`); automatic signing makes them.

Build and install on a connected iPhone:

```sh
scripts/build-noon-link-xcframework.sh
xcodebuild -project noon-phone/NoonPhone.xcodeproj -scheme NoonPhone -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/noon-phone -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> build/noon-phone/Build/Products/Debug-iphoneos/Noon.app
```

Or open the project in Xcode, choose your iPhone, and Run.

## What you need

- **Noon open on the Mac**, and the Mac awake ("Keep this Mac awake while
  it's plugged in" keeps a Mac on power from sleeping when left alone). The
  phone says why when it can't connect ("Staying reachable"), and the Mac's
  words when Noon there turns it away.
- **A network that lets HTTPS out** on both, for the relay; a direct path is
  used when one exists.
- **Nothing else:** no Remote Login, no Tailscale, no account.

## When someone reports a problem (PH24)

**Support** on the pairing screen and in the task list's menu opens the
[Noon support page](https://thenoonlight.com/support/). It covers pairing,
connection errors, removing a phone and how to send a report.

Noon sends no analytics, so the phone keeps what a report needs: **Copy Connection
Details**, in the task list's menu and on the pairing screen, copies the app's and iOS's
versions, what the phone thinks now, and the connection's last 100 events with their
times (`ConnectionLog`): dialling, the relay or a direct path, silence, what the Mac said
as it left, the app leaving the screen. The same thing again is counted, not repeated. It
holds nothing a terminal printed, nothing typed, no task's or computer's name, no
address, relay, key or token; it's kept on this phone (UserDefaults) and goes nowhere by
itself.

## Checks

- `swift test --package-path Core --filter Phone`: the protocol, the key file,
  the socket and the relay.
- `swift test --package-path Terminal --filter TerminalPhoneSizeTests`: the
  size on the Mac's side.
- `PhoneUpkeepTests`, `OpenAtLoginTests` (Core, PH21; stand-ins for the gateway and
  macOS's login items): a socket made again, when a stuck or silent gateway is started again,
  the login item's states.
- `TerminalSessionTests` (NoonPhoneKit, PH22; stand-ins for the emulator and the
  Mac): when the Terminal screen opens, whose size it shows, when it's shown (PH26), what is
  sent.
- `scripts/build_phone_app.sh` (PH22, in `verify.sh app`): the iPhone app and its
  extensions build for the simulator.
- `scripts/test_phone_terminal.sh` (in `verify.sh app`, under a minute): the
  Terminal screen's view in an iOS simulator process, no app launched: what
  scrolling sends an agent, a flick's place kept, Hide Keyboard, the cover (PH26).
- `scripts/test_phone_versions.sh` (PH16, in `verify.sh app`; under a minute
  once 0.6.0's code is built in `build/phone-versions`): `PhoneProbeTests` with
  0.6.0's phone code against this Mac side, and this phone against 0.6.0's Mac
  side with its gateway.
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
  - `PhoneSlowNetworkTests` (Core, PH19): the bars above, with `bad_link`
    (noon-link's example, a proxy with a rate and a delay) between the phone and
    its relay. `NOON_PHONE_FLOOD_SECONDS=300` runs the endless one for five minutes;
  - `NoonClientTests` (NoonPhoneKit): the app's client pairs, lists, relays a
    terminal and goes on where its screen was after a drop, follows the Mac
    to a new relay, and shows the Mac's words when removed, when the code is
    spent and when Noon isn't ready; and (PH12) says the Mac went to sleep,
    Noon was closed (and keeps saying it while it retries), the Mac isn't
    answering, the relay can't be reached, and the phone has no network;
  - `TerminalTruthTests` (NoonPhoneKit, PH18): a lost link, failed typing, an
    interruption, a resumed task, a removed phone and leaving right after
    typing, with this Mac's messages and with 0.6.0's;
  - `NoonClientReturnTests` (NoonPhoneKit, PH20): the network gone for 1.5 s and for
    4 s, back as it was or as another one, 20 times; typing into a dead link.
- `cargo test --manifest-path noon-phone/link/Cargo.toml`: the gateway's
  own tests, `--pick-relay`, a relay that wants a token, and the app's last
  words reaching the phone as Noon quits included; the C API's
  `noon_link_relay_connected`.
- `scripts/test_phone_link.sh --interruptions` (PH13, in `verify.sh app`;
  about two minutes): what interrupts the path, through the real gateway:
  - `PhoneInterruptionTests` (Core, with `noon-phone-probe`, which can
    `--ping`): two phones on one task hold its size until both leave; a
    phone frozen with SIGSTOP is let go past the silence limit and its hold
    given back, while one that pings is kept;
  - `NoonClientInterruptionTests` (NoonPhoneKit, each test with its own
    `local_relay`, which takes `stop <n>` and `start <n>` to restart a
    relay on its port with its certificate): a relay restart under a phone
    that can only use it (the phone says it can't reach the relay, the
    gateway reads offline, both come back by themselves); a gateway restart
    (the phone comes back with its key alone, its terminal where it was); a phone given no direct address moving from the relay to a
    direct path on the same connection; a phone with no direct path
    working on the relay; a Mac frozen with SIGSTOP let go past the phone's
    silence limit and found again.
  - Not checked here: a direct path lost mid-session falling back to the
    relay. Both ends are on this Mac, and taking a path away needs a
    firewall rule (root); the checklist's "Wi-Fi to cellular mid-session"
    row covers it on a phone. The direct path goes over the Mac's network
    addresses, so these checks need a network interface up (as the
    "can't be reached" ones already do).
- `scripts/test_phone_link.sh --soak [seconds]` (PH24; 150 s in `verify.sh app`, an hour
  on GitHub's runners for each release of either app): `PhoneSoakTests`, ten phones at
  once, each the app's own `NoonClient` in a process of its own (`noon-phone-probe
  --client`), two to a task, with the Mac's side as the app runs it. Between them and the
  relays stand slow, stalling networks (`bad_link`), and one after another, in a random
  order: the network goes, or becomes another; connections cut or stalled, up to 45 s;
  40 KB a second under a flood; either relay gone, or both; the gateway killed or frozen;
  Noon opened again; phones suspended, or away. After each, every phone has its live
  terminal back within 45 s and what it types next arrives; each key typed arrived once
  and in order, or the phone said, long enough to be seen, that it may not have; and each
  line printed was shown once and in order, but where the Mac says it skipped some. At the
  end every screen ends as the agent's does. In a run of about a quarter of an hour or
  more, the memory of the gateway (one lives through the last third), of Noon's side and
  of each phone mustn't grow. `NOON_PHONE_SOAK_SEED` repeats a run's order,
  `NOON_PHONE_SOAK_ONLY=cut,stall` keeps to some troubles, and a phone that loses typing
  without a word prints its connection details.
- `scripts/test_relay_kit.sh` (in `verify.sh fast`): `deploy/relay/relay.toml`
  with the real iroh-relay 1.7.0 on this Mac (a test certificate in place of
  Let's Encrypt): `check-relay.sh` finds it healthy, and the gateway comes
  online through it with the token and not with another.
- Notifications (PN1, PN2): Core's `PhonePushTests` (the seal, the card's and the
  alerts' rules, each piece of news told one way, the service with a stand-in server); `noon-push`'s own tests
  (the real server over TLS, a stand-in Apple); `noon-phone/push/tests/requests.jsonl`,
  which Core's tests write and both check; `NoonClientTests` (what the Mac hears,
  from the background too). `NOON_CARD_RENDERS=<folder> swift test --package-path
  noon-phone/NoonPhoneKit --filter PhoneCard` draws the card with made-up tasks.
  Not checked without a phone and Apple's key: a real delivery.
- `scripts/render_screens.sh --only settings-iphone,settings-iphone-unreachable,iphone-relay,iphone-preparing,iphone-pair,iphone-paired`.

## Not yet

- Hands-on acceptance on a phone (UI_ACCEPTANCE_CHECKLIST.md, "Noon for iPhone").
- TestFlight or the App Store (PH14, below).
- Starting, stopping or merging tasks from the phone, and the map.

## TestFlight (PH14)

In the app: a Licenses screen (`Licenses.json`, written and checked by
`scripts/generate-notices.py`: noon-link's iOS graph, SwiftTerm and Rust's standard
library) and
`PrivacyInfo.xcprivacy` (no tracking; saved settings `CA92.1` for the text size, file
timestamps `C617.1` for the `stat` calls of Rust's standard library and SwiftTerm). The
release refuses a build that uses more than it declares, or a private call
(`iphone_build.py`; RELEASE_PACKAGING.md, "The iPhone app's release").

Internal testers (people in the App Store Connect team) need steps 1 to 3 and an
upload (7). Outside testers need a review by Apple first, and so steps 4 to 6 too
([its guidelines](https://developer.apple.com/app-store/review/guidelines/), 2.1, 2.2
and 5.1.1).

The words to paste are in [TESTFLIGHT.md](TESTFLIGHT.md).

The maintainer's, in App Store Connect:

1. **An app record** for `dev.thenoonlight.noon`.
2. **Encryption.** `ITSAppUsesNonExemptEncryption` is NO in its Info.plist (the
   maintainer's answer, December 25), so App Store Connect doesn't ask. It uses standard published algorithms (TLS 1.3 through iroh) that
   aren't Apple's, for which Apple asks for no document unless the app is offered in
   France, which needs a French declaration
   ([Apple's table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption)).
   Apple also says a yearly self-classification report to the U.S. government may be
   due, which is the maintainer's to settle. Offering the app in France, or adding
   encryption of our own, changes the answer.
3. **Privacy answers.** Noon has no analytics or account, and what is typed and shown
   is encrypted between the phone and the Mac. The relay sees both IP addresses, the
   device keys and connection times; whose relay it is decides the answer (n0's
   public ones today).
   The answers and `PrivacyInfo.xcprivacy` (Device ID, for app functionality) must say the same.
4. **A privacy policy**: `https://thenoonlight.com/privacy/`, in App Store Connect and in
   the app beside Licenses. It must change if Noon runs the default relay itself: it says
   the maintainer receives nothing a relay sees.
5. **A way for Apple to try it.** Without a Mac that runs Noon and a fresh code, a
   reviewer sees only the pairing screen: a video and notes with the build, a Mac they
   can pair with, or a demo mode Apple agrees to.
6. **A relay for other people** (`deploy/relay/`), before outside testers use the app.
7. **Each upload**, on the maintainer's word. The public link goes on the site once
   Apple has reviewed the first build for outside testers.
