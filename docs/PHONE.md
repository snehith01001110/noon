# Noon for iPhone

Noon for iPhone shows the tasks Noon has open on your Mac. Open one to watch
its terminal live and type to its agent, the way tmux and a terminal app over
Tailscale let you. It's the user's request of December 17, 2026 (PH1–PH5).

It isn't on the App Store or TestFlight yet. Build it from
`noon-phone/NoonPhone.xcodeproj` (below).

This page describes the SSH transport on `main` today. The
[phone anywhere sprint](PHONE_ANYWHERE_SPRINT.md) replaces it, so that the
phone reaches the Mac from any network with nothing else installed: no
Tailscale and no Remote Login.

## How it reaches the Mac

```text
iPhone ──SSH (Tailscale or Wi-Fi)──> sshd ──forced command──> nc -U phone-<id>.sock
                                                                    │
                    Noon.app: PhoneBridge ─ PhoneRelay ─ RuntimeClient ─ atlas-runtime
```

- **No new port.** Noon opens no network port. The phone uses macOS's own SSH
  server (Remote Login). The Mac app serves one Unix socket for each paired
  phone, `phone-<id>.sock`, in its data folder (mode 0600 in the 0700 folder,
  peers of another user refused). It serves a phone's socket only while that
  phone is paired.
- **The Mac app relays, not the runtime.** The runtime takes one client at a
  time (PROTOCOL.md, "Connections"), and that client is the app. The app holds
  every computer's connection, so the phone also sees the tasks on SSH hosts.
- **The phone's key can do one thing.** Each paired phone has one line in
  `~/.ssh/authorized_keys`:

  ```text
  restrict,command="/usr/bin/nc -U '<data>/phone-<id>.sock'" ssh-ed25519 AAAA… noon-iphone:<id>
  ```

  - `restrict` turns off forwarding, agent forwarding, X11 and terminals.
  - The forced command replaces whatever the phone asks to run.
  - The socket a connection arrives on tells the Mac which phone's key
    opened it. The command is one program with no shell syntax, so it
    works whatever the user's login shell is (zsh, bash, fish).
  - A Noon build lists and removes only lines that lead to its own data
    folder. A Debug build with its own data never touches the app's phones.

  Noon edits only lines that end in its tag. It writes the file atomically
  (beside it, then renamed; through a symlink, beside its target), and keeps
  every other line byte for byte.

## The gateway (PH7; the app adopts it in PH8)

The [phone anywhere sprint](PHONE_ANYWHERE_SPRINT.md) replaces sshd and the
forced command with `noon-phone-gateway` (`noon-phone/link/src/gateway.rs`).
It's embedded beside `atlas-runtime` by the "Build and embed phone gateway"
phase (`scripts/build-phone-gateway.sh`), and run by Core's `PhoneGateway`.

- **Its options:** `--data <folder>` (Noon's data folder) and
  `--relay <url>` (exactly one relay). For tests only: `--relay-root <der>`
  and `--relay-only`.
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
| `ready` | `id`, `relay`, `addrs`, `online` | Bound. `online` says whether it reached its relay within 15 s. |
| `paired` | `phone`, `endpoint` | A phone presented an open pairing's secret. |
| `error` | `message` | A command it refused. Nothing changed. |

A phone ID is 1–32 lowercase letters and digits: it names
`<data>/phone-<id>.sock`.

**A phone's connection:**

- One QUIC stream (ALPN `dev.thenoonlight.noon/phone/1`).
- **A pairing phone's first line is** `{"type":"pair","secret":"…"}`. The
  gateway answers `{"type":"paired"}`, then joins the stream to the phone's
  socket.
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

1. Settings → iPhone → **Pair iPhone…**. Noon makes an Ed25519 key for the
   phone, writes its line and shows a QR code:
   `noon://pair#<base64url JSON>`. The JSON (`PhonePairing`) holds:
   - the phone's ID;
   - the Mac's name and user;
   - addresses: Tailscale's (100.64.0.0/10) first, then `<LocalHostName>.local`
     and the Mac's private IPv4 addresses;
   - the port (22) and the Mac's SSH host key (`/etc/ssh/ssh_host_ed25519_key.pub`);
   - the key's 32-byte seed.
2. The phone scans it, with its Camera app (the `noon` URL scheme opens Noon)
   or with the scanner in Noon. It keeps the pairing in its Keychain, on that
   device only. The Mac doesn't keep the private key. If the phone is already
   paired, a link asks before it replaces the pairing, and shows the Mac's
   name and its SSH host key's fingerprint (`ssh-keygen -lf
   /etc/ssh/ssh_host_ed25519_key.pub` prints the same one). A link can come
   from anywhere, and a pairing for someone else's Mac would send them what
   you type.
3. **The code works once.** On its first connection the phone makes its own
   Ed25519 key and sends its public half (`rekey`). The Mac puts it in place of
   the code's key and answers `rekeyed`. Only then is the phone paired, and the
   sheet says so. A key seen in the code, or in a copied link, no longer gets
   in. If the phone doesn't hear the answer, it tries its new key next time.
   A paired phone can't change its key again; pair it again to do that.

A key no phone used is removed when the sheet closes, after 10 minutes, or at
Noon's next start. **Remove** in Settings deletes the phone's line and closes
its connections.

Anyone who sees the QR code before the phone connects can pair with it, as
with any SSH private key. The sheet says so. **Copy Link** puts the link on
this Mac's pasteboard only (not Universal Clipboard), marked concealed and
transient so clipboard managers don't keep it.

## The protocol (version 2)

One JSON object a line (`PhoneProtocol.swift`, in Core and linked into
`noon-phone/NoonPhoneKit`). Lines longer than 1 MiB close the connection. A side
ignores messages it doesn't know, and any line before the first JSON one (a
login shell's greeting, for example).

| From | Message | Fields | Meaning |
| --- | --- | --- | --- |
| phone | `hello` | `version`, `device` | First message. A different version is refused with an `error` that says which side to update. |
| phone | `open` | `id`, `cols`, `rows` | Shows the task's terminal. The PTY takes this size, then its history and live output follow. |
| phone | `input` | `id`, base64 `data` | Bytes for the agent, sent on in order, 4096 at a time (`session.input`). Only for an open terminal. |
| phone | `resize` | `id`, `cols`, `rows` | The phone's terminal changed size (1–500). |
| phone | `close` | `id` | Leaves the terminal. Its PTY returns to the Mac's size. |
| phone | `rekey` | `key` | The phone's own `ssh-ed25519` public key, on its first connection. Refused once the phone is paired. |
| phone | `ping` | | Every 10 s. The Mac closes a connection it hasn't heard from in 30 s, which lets go of the terminal's size. |
| Mac | `welcome` | `version`, `mac` | The phone is paired and greeted. |
| Mac | `rekeyed` | | The phone's own key replaced the code's. |
| Mac | `tasks` | `tasks` | The Agents list's tasks, sent whenever they change (checked each second). Waiting first, then working, then running, then ended. |
| Mac | `output` | `id`, base64 `data` | What the terminal printed, at most 256 KiB a message. |
| Mac | `ended` | `id`, optional `message` | The task ended, or its computer can't be reached. |
| Mac | `error` | `message` | Shown to the user. A refusal closes the connection after it. |
| Mac | `ping` | | Every 10 s. The phone treats 25 s without a byte as a dead link and reconnects. |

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

- `noon-phone/NoonPhoneKit`: a Swift package for iOS 17 and macOS 14.
  - `SSHLink`: an SSH channel on swift-nio-ssh, with the phone's key and the
    Mac's host key pinned.
  - `NoonClient`: tries every address at once (each 250 ms after the one
    before it) and keeps the first that completes SSH. It reconnects with
    backoff (1, 2, 4, 8, 15 s), replays the open terminal after a reconnect,
    and keeps the pairing.
  - `noon-phone-probe`: a command-line phone for checks.
- `noon-phone/NoonPhone.xcodeproj`: the app, `dev.thenoonlight.noon`, signed
  automatically with the team. It has three screens: Pair, Tasks and Terminal.
  The Terminal screen uses SwiftTerm's iOS view from `Terminal/vendor/SwiftTerm`.
- It connects while it's on screen and lets go in the background. Notifications
  while it's closed need a push service and are out of scope.

Build and install on a connected iPhone:

```sh
xcodebuild -project noon-phone/NoonPhone.xcodeproj -scheme NoonPhone -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/noon-phone -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> build/noon-phone/Build/Products/Debug-iphoneos/Noon.app
```

Or open the project in Xcode, choose your iPhone, and Run.

## What you need

- **Remote Login on the Mac:** System Settings → General → Sharing. Settings
  → iPhone says when it's off.
- **Noon open on the Mac**, and the Mac awake. The phone says "Noon isn't open
  on <Mac>" when the socket doesn't answer.
- **Away from the Mac's network:** Tailscale on both. The QR code lists the
  Mac's Tailscale address first.

## Checks

- `swift test --package-path Core --filter Phone`: the protocol, the key file,
  the socket and the relay.
- `scripts/test_phone_ssh.sh`: the whole path over real SSH. It starts a
  private `sshd` on a loopback port with its own keys and its own
  `authorized_keys` in a temporary folder; your own SSH files are never read
  or written. It covers:
  - pairing, the task list, a terminal and typing, through Core's relay
    (`PhoneSSHTests`);
  - a changed host key, a removed key, a forgotten phone;
  - the forced command refusing what `ssh` asks to run instead;
  - the client racing an unreachable address, reconnecting with a clean
    screen, and saying when Noon is closed (`NoonClientTests`).
- `swift test --package-path Terminal --filter aPhoneHold`: the size hold.
- `scripts/render_screens.sh --only settings-iphone,iphone-pair,iphone-paired`.

## Not yet

- Hands-on acceptance on a phone (UI_ACCEPTANCE_CHECKLIST.md, "Noon for iPhone").
- TestFlight or the App Store, and the app's third-party notices (swift-nio,
  swift-nio-ssh, swift-crypto and their dependencies, all Apache-2.0) for that
  distribution.
- Starting, stopping or merging tasks from the phone, and the map.
