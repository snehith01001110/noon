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
- **App privacy: still open.** Noon itself collects nothing: no account, no analytics, no
  ads. What is typed and shown goes between the iPhone and its Mac, encrypted from end to
  end. But the relay sees both devices' IP addresses, their device keys, connection times
  and how much data passes, and by default it is n0's. Apple counts what a partner whose
  code is in the app keeps for longer than a request needs, and n0 doesn't say how long it
  keeps this. Before answering "Data Not Collected": have n0's answer, or use a relay that
  keeps nothing, or else declare it (likely Device ID) here and in `PrivacyInfo.xcprivacy`.
- **Notifications (from PN1):** the phone's Apple push token goes to the user's own
  Mac and passes through Noon's push server, which stores nothing and
  holds the token in memory for some minutes, to limit how much is sent to it. Whether
  that is "longer than needed to service the request" (Apple's wording for collected)
  is the maintainer's to decide before the next upload, and add notifications to the privacy page.
- **Privacy policy URL:** `https://thenoonlight.com/privacy/`

## For outside testers

**Beta app description**

> Noon for iPhone shows the coding agents running in Noon on your Mac. See which ones
> are working and which are waiting for you, open a task's terminal, and answer from
> your phone. You need a Mac with Noon 0.6.0 or later (free, thenoonlight.com).

**What to test**

> Pair with your Mac: Noon → Settings → iPhone → Pair iPhone…, then scan the code.
> Open a task and type to its agent. Leave Wi-Fi and see whether it stays connected.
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
