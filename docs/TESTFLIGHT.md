# TestFlight: what to enter

For Noon for iPhone (PHONE.md, "TestFlight"). The answers under "Your declarations"
are the maintainer's to confirm: they are statements to Apple.

## The app record

Created; the bundle ID was registered by hand first. Kept for reference.

App Store Connect → Apps → + → New App.

| Field | Enter |
| --- | --- |
| Platform | iOS |
| Name | theNoonlight (the record, created December 21, 2026) |
| Primary language | English (U.S.) |
| Bundle ID | `dev.thenoonlight.noon` (if it isn't offered, register it first: developer.apple.com → Certificates, Identifiers & Profiles → Identifiers → + → App IDs, Explicit) |
| SKU | `noon-iphone` |
| User access | Full Access |

The home-screen name stays "Noon" whatever the store's name is.

## Your declarations

- **Encryption** (asked for each build). The app uses standard published algorithms
  (TLS 1.3 and QUIC, through iroh) in addition to Apple's own. Leave France out of the
  app's countries for now: offering it there with this needs a French declaration.
  Apple also says a yearly self-classification report to the U.S. government may be due.
- **App privacy: declare Device ID,** for App Functionality, not linked to the user, not
  for tracking; `PrivacyInfo.xcprivacy` says the same. Give this answer in App Store
  Connect before the next upload. Noon itself has no account, analytics or ads, and what
  is typed and shown goes between the iPhone and its Mac, encrypted from end to end. But:
  - the relay sees both devices' IP addresses, their device keys, connection times and how
    much data passes. By default it is n0's, which doesn't say how long it keeps this, and
    Apple counts what a partner whose code is in the app keeps;
  - with notifications on, the phone's Apple push token goes to the user's own Mac and
    passes through Noon's push server, which stores nothing and holds the token in memory
    for some minutes, to limit how much is sent to it.
- **Privacy policy URL:** `https://thenoonlight.com/privacy/`

## The keys on GitHub

Once, by the maintainer, and again each year when they expire. No agent should see these
files. Put the five of them in one new folder, for example `~/NoonKeys`:

1. **The certificate.** Xcode → Settings → Accounts → the team → Manage Certificates… → + →
   Apple Distribution. Then Keychain Access → login → My Certificates → right-click "Apple
   Distribution" → Export…, as a `.p12` with a new password.
2. **Three profiles.** developer.apple.com → Certificates, Identifiers & Profiles → Profiles
   → + → App Store Connect, once for each ID, choosing that certificate (the newest, if two
   are listed): `dev.thenoonlight.noon`, `dev.thenoonlight.noon.card` and
   `dev.thenoonlight.noon.alerts`. Download each.
3. **The upload key.** App Store Connect → Users and Access → Integrations → App Store
   Connect API → Team Keys → +, access **App Manager**. Download `AuthKey_….p8` (Apple gives
   it once) and copy the issuer ID above the list.

Then, in Terminal, `scripts/release/iphone_keys.py ~/NoonKeys`: it checks that they belong
together and work, and stores them in the `release` environment. Keep the `.p12` and its
password somewhere safe and delete the folder. If one leaks, revoke it where it was made.

## For outside testers

**Beta app description**

> Noon for iPhone shows the coding agents running in Noon on your Mac. See which ones
> are working and which are waiting for you, open a task's terminal, and answer from
> your phone. You need a Mac with Noon 0.7.0 or later (free, thenoonlight.com).

**What to test**

> Pair with your Mac: Noon → Settings → iPhone → Pair iPhone…, then scan the code.
> Open a task and type to its agent. Turn on notifications, lock the iPhone and see
> whether the live card follows your agents. Leave Wi-Fi and see whether it stays connected.
> Tell us what the app said when it couldn't reach your Mac.

**Notes for Apple's reviewer**

> Noon for iPhone is a companion to Noon, a free, open-source Mac app
> (https://thenoonlight.com). It has no accounts or sign-in. The iPhone shows and
> controls the terminals of tasks in Noon on the user's own Mac, including tasks Noon
> runs on the user's other computers over SSH; it runs no code itself. Without a paired
> Mac it shows only the pairing screen.
>
> To try it: install Noon on an Apple silicon Mac with macOS 27, open Settings →
> iPhone → Pair iPhone…, and scan the code with the app. In Noon, add any Git
> repository, start a task, and open it on the iPhone. The attached video shows each
> step.

The video is the maintainer's to record: pairing, the task list, typing to an agent.

## The App Store, later

Only at the maintainer's word. It needs, besides the above, a binary with no private
API (noon-link leaves out noq's `fast-apple-datapath`, which names `sendmsg_x` and
`recvmsg_x`) and Apple's review.

For App Review, open Noon and tap **Try a Demo** on the pairing screen. The
demo opens a sample task list and terminal that work without a Mac or network.
Open **Review the example settings** and type a response to see the terminal
update. **Leave Demo** returns to the pairing instructions.
