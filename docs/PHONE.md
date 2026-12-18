# Noon for iPhone

Noon for iPhone shows the tasks Noon has open on your Mac. Open one to watch
its terminal live and type to its agent, the way tmux and a terminal app over
Tailscale let you. It's the user's request of December 17, 2026 (PH1–PH5).

It isn't on the App Store or TestFlight yet. Build it from
`Phone/NoonPhone.xcodeproj` (below).

## How it reaches the Mac

```text
iPhone ──SSH (Tailscale or Wi-Fi)──> sshd ──forced command──> nc -U phone.sock
                                                                    │
                    Noon.app: PhoneBridge ─ PhoneRelay ─ RuntimeClient ─ atlas-runtime
```

- **No new port.** Noon opens no network port. The phone uses macOS's own SSH
  server (Remote Login). The Mac app serves a Unix socket, `phone.sock`, in its
  data folder (mode 0600 in the 0700 folder, peers of another user refused).
  It serves the socket only while at least one phone is paired.
- **The Mac app relays, not the runtime.** The runtime takes one client at a
  time (PROTOCOL.md, "Connections"), and that client is the app. The app holds
  every computer's connection, so the phone also sees the tasks on SSH hosts.
- **The phone's key can do one thing.** Each paired phone has one line in
  `~/.ssh/authorized_keys`:

  ```text
  restrict,command="(echo noon-phone <id>; exec /bin/cat -u) | exec /usr/bin/nc -U '<data>/phone.sock'" ssh-ed25519 AAAA… noon-iphone:<id>
  ```

  - `restrict` turns off forwarding, agent forwarding, X11 and terminals.
  - The forced command replaces whatever the phone asks to run.
  - The command's first line names the phone, so the Mac knows which key
    opened the channel. A name that isn't paired is refused.

  Noon edits only lines that end in its tag. It writes the file atomically
  (beside it, then renamed; through a symlink, beside its target), and keeps
  every other line byte for byte.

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
   device only. The Mac doesn't keep the private key.
3. When that phone first connects, the sheet says it's paired.

A key no phone used is removed when the sheet closes, after 10 minutes, or at
Noon's next start. **Remove** in Settings deletes the phone's line and closes
its connections.

Anyone who sees the QR code before the phone connects can pair with it, as
with any SSH private key. The sheet says so.

## The protocol (version 1)

One JSON object a line (`PhoneProtocol.swift`, in Core and linked into
`Phone/NoonPhoneKit`). Lines longer than 1 MiB close the connection. A side
ignores messages it doesn't know, and any line before the first JSON one (a
login shell's greeting, for example).

| From | Message | Fields | Meaning |
| --- | --- | --- | --- |
| phone | `hello` | `version`, `device` | First message. A different version is refused with an `error` that says which side to update. |
| phone | `open` | `id`, `cols`, `rows` | Shows the task's terminal. The PTY takes this size, then its history and live output follow. |
| phone | `input` | `id`, base64 `data` | Bytes for the agent, sent on in order, 4096 at a time (`session.input`). Only for an open terminal. |
| phone | `resize` | `id`, `cols`, `rows` | The phone's terminal changed size (1–500). |
| phone | `close` | `id` | Leaves the terminal. Its PTY returns to the Mac's size. |
| Mac | `welcome` | `version`, `mac` | The phone is paired and greeted. |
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
- Holds are counted, so two phones on one task release it only when both leave.

The phone's emulator doesn't answer terminal queries while it replays output.
The Mac's view of the task gives those answers.

## The iPhone app

- `Phone/NoonPhoneKit`: a Swift package for iOS 17 and macOS 14.
  - `SSHLink`: an SSH channel on swift-nio-ssh, with the phone's key and the
    Mac's host key pinned.
  - `NoonClient`: tries every address at once (each 250 ms after the one
    before it) and keeps the first that completes SSH. It reconnects with
    backoff (1, 2, 4, 8, 15 s), replays the open terminal after a reconnect,
    and keeps the pairing.
  - `noon-phone-probe`: a command-line phone for checks.
- `Phone/NoonPhone.xcodeproj`: the app, `dev.thenoonlight.noon`, signed
  automatically with the team. It has three screens: Pair, Tasks and Terminal.
  The Terminal screen uses SwiftTerm's iOS view from `Terminal/vendor/SwiftTerm`.
- It connects while it's on screen and lets go in the background. Notifications
  while it's closed need a push service and are out of scope.

Build and install on a connected iPhone:

```sh
xcodebuild -project Phone/NoonPhone.xcodeproj -scheme NoonPhone -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/Phone -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> build/Phone/Build/Products/Debug-iphoneos/Noon.app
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
