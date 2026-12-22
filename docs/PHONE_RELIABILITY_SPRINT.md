# The phone reliability sprint (PH16–PH24)

Written on December 21, 2026, at the user's request: review the iPhone app,
then plan how to make it "incredibly bulletproof", working for all users, and
simple. The user's word to build it came on December 22, and PH16–PH24 were done that day;
what's left is the user's ("Waiting on the user"). [PHONE.md](PHONE.md) says how the app
works today; the verdict and findings below are from before.

## Verdict

**Keep the design.** One encrypted link per phone, dialled by key, directly
or through a relay; the Mac app does the work and the phone is a thin screen.
It is small (about 1,400 lines of Swift on the phone), pairing is sound, and the
restart, sleep and removal cases are tested. Nothing needs a rewrite.

**It isn't bulletproof yet.** The happy path is well tested. The weak spots
are what happens on a slow network, after an error, on someone else's Mac or
phone, and when the two apps' versions differ. No hands-on pass on a real
iPhone is recorded either.

## What the review found

"Reproduced" means a throwaway test showed it on December 21 (tests and
results in `build/PhoneReview/` of the main checkout). "Read" means it is
plain in the code but wasn't run.

### Can lose the pairing or shut a user out

1. **One failed read forgets every phone.** Noon reads `phones-v1.json` at
   start and saves it back at once. If the read fails, it saves an empty
   list. Reproduced (`PhoneLinkBook.load`, `PhoneBridge.start`).
2. **A long user name can't pair at all.** The phone's socket path has a
   103-byte limit in macOS; a home folder name over 21 characters passes it.
   Reproduced (`PhoneSocketServer.start`).
3. **Any future version bump cuts everyone off.** Each side must have exactly
   the same protocol version, but the Mac and iPhone apps update separately.
   One task row with a missing field also hides the whole task list
   (reproduced).
4. **Scanning another Mac's expired code forgets the working one.** The old
   pairing is overwritten before the new Mac accepts. Read
   (`NoonClient.pair`).
5. **The phone can replace its own key.** Any failed Keychain read counts as
   "no key", so a new one is made over the old, and saving deletes before it
   adds. iOS can start an app before the first unlock, when such reads fail.
   Read (`KeychainPairingStore`).
6. **One relay, no spare.** If it goes down or away, no phone off the Mac's
   network can connect. Changing it makes every phone not connected at that
   moment pair again. Today it is one of n0's public relays, meant for
   testing. Read.

### Says something untrue, or nothing

7. **The terminal screen never says it's disconnected.** It keeps the last
   status ("Working"), and what you type is dropped silently. Loss
   reproduced; the missing notice read (`TerminalScreen`).
8. **A typing error is hidden, then blamed for something else.** "Your typing
   didn't reach the agent" isn't shown while connected, and appears later as
   the reason for an unrelated disconnect. Reproduced.
9. **One hiccup ends the terminal for good.** Any error reading output (a
   host reconnecting, say) tells the phone the task ended. Nothing reopens
   it, and the "ended" note stays even after a reconnect or Resume. Error
   part reproduced; the note read.
10. **A removed phone dials forever** (every 15 s) and offers no "Pair Again".
    Reproduced.
11. **A gateway that keeps failing says nothing in Settings** unless the
    pairing sheet is open. Read (`PhoneLinkController.handle`).

### Slow or fragile on a bad network

12. **Fast output drops the link.** The Mac queues output without waiting for
    the phone and hangs up at 16 MB; the phone reconnects and it can start
    over. Before that, your typing waits behind the queue. Reproduced with an
    endless source; how often real agents do it isn't measured.
13. **Every open and reconnect resends the whole history**, up to 1 MiB
    (1.4 MB on the wire): about 11 s at 1 Mbit/s.
14. **Coming back is slow.** A dead link takes 25–30 s to notice, and a retry
    can wait 15 s more though the network is already back. Read.

### The Mac's side

15. **Noon must be open, and nothing opens it** after a restart or a macOS
    update. Read.
16. **Nothing guards against App Nap** when the Mac is on battery or "Keep
    this Mac awake" is off, so the pings and task list could stall. Read;
    whether it happens isn't measured.
17. **A socket that fails to start isn't tried again** until the phone list
    changes, and nothing restarts a gateway that is running but stuck
    offline. Read.
18. **A crash hides behind a memory leak.** Freeing a phone's connection while
    it's open crashes Noon; only a known leak (FOLLOW_UPS.md, PH12) prevents
    it. Reproduced. Fix both together.

### Other users' devices, and upkeep

19. **The scanner needs a recent chip and camera permission.** Otherwise Scan
    Code is greyed out with no reason; iPads on iOS 17 with older chips are
    affected. Read; needs a device to confirm.
20. **Scanning without the app installed leads nowhere** (`noon://` means
    nothing to that iPhone). Read.
21. **No automatic check builds the iPhone app**, and its terminal logic sits
    where no test reaches it.

**Already being fixed elsewhere:** glancing at Notification Center dropped
the link, and the phone and Mac fought over the terminal's size (PH15, the
task "iPhone notifications and Mac layout").

## The plan

Three stages, one ticket at a time, each with its own tests and one fresh
review. Every reproduced finding becomes a permanent test that fails first.
PH17 went first (December 22): PH15 and the `phone/testflight` branch, which
change PH16's files, weren't on `main` yet.

### Stage 1: never lose anyone, never mislead (before outside testers)

- **PH16, versions don't have to match** (3).
  - Freeze the version at 2, which the released Mac app (0.6.0) requires.
    New abilities are named in a `features` list in `hello` and `welcome`;
    each side uses only what both have.
  - One bad task row is skipped, not the list.
  - Check: the new phone against 0.6.0's protocol, and the 0.6.0 phone code
    against the new Mac.
- **PH17, a pairing is never lost** (1, 2, 4, 5).
  - The Mac never saves over a list it couldn't read: it says so, retries,
    and sets a damaged file aside.
  - The phone tells "no key" from "can't read it now", updates in place, and
    keeps the old pairing until the new Mac accepts.
  - A long home folder's name works: the phone sockets stay in the data
    folder, and both ends reach them by a short path.
  - Why a phone is turned away travels as a code, so the phone knows whether
    trying again can help.
  - Check: each failure injected; a data folder over 120 characters pairs.
- **PH18, the phone always tells the truth** (7–11).
  - The terminal shows a clear "Reconnecting…" bar and doesn't take typing
    while offline.
  - The Mac confirms typing. If the link drops first, the phone says "Your
    last typing may not have arrived". It is never resent by itself: a late
    "y" could answer a different question.
  - "Interrupted" and "ended" become different messages. An interrupted
    terminal reopens by itself, and so does a resumed task.
  - Removed or expired: stop dialling, show Pair Again.
  - Settings → iPhone shows a gateway problem whenever there is one.

### Stage 2: good on bad networks

- **PH19, slow networks** (12, 13, 18).
  - The Mac reads more output only when the phone has taken what was sent (at
    most 512 KB waiting, in Noon and in the gateway). The phone does the same.
  - `open` can say "after output N", so a reconnect sends only what's new. If
    that's gone, the screen is cleared and replayed.
  - Bars: endless output for 5 minutes at 1 Mbit/s with no disconnect, steady
    memory, and a key's echo under 1 s beyond the network's own delay;
    reconnecting to a quiet terminal sends under 20 KB.
- **PH20, back in seconds** (14).
  - The phone redials the moment iOS says the network is back. On a network
    change it asks the Mac for an answer and redials after 2.5 s of silence (5 s
    was planned; the bar needs the rest for dialling).
  - Bar: connected within 5 s of the network returning, 19 times out of 20.
- **PH21, the Mac looks after itself** (15–17).
  - Failed sockets are retried. A gateway offline for 60 s while the Mac has a
    network, or 20 s after waking, is restarted.
  - Noon asks macOS not to nap it while a phone is connected.
  - "Open Noon when you log in", offered after pairing, off until chosen.

### Stage 3: every user, no single point of failure

- **PH22, every iPhone and iPad** (19–21).
  - One scanner built on the plain camera API, with words and a Settings link
    when the camera is off.
  - The QR code becomes an https link on thenoonlight.com: it opens the app if
    installed, else a page saying where to get it. The secret stays after the
    `#`, which browsers don't send. `noon://` codes keep working. Needs the
    TestFlight or App Store link.
  - The terminal's logic moves into NoonPhoneKit with tests, and the checks
    build the iPhone app.
  - **Built, but for the web link:** the phone reads both forms of the code. The Mac
    goes on showing `noon://` until the page and the app's link are there, and until
    phones that only read `noon://` (0.1.0 (1)) have been updated.
- **PH23, two relays** (6).
  - The Mac stays reachable through a main and a spare relay; the code carries
    both, and the phone tries the second when the first fails. Changing one
    relay reaches absent phones through the other, so nobody pairs again.
  - First a short experiment: iroh keeps one home relay per endpoint, so this
    means two endpoints with the Mac's one key. If that doesn't hold up, stop
    and report.
  - Check: kill either relay; phones come back within 20 s.
  - **Built** (PHONE.md, "The relays"): two endpoints hold up, one for each relay. A phone
    is back 10 s after either relay stops. The default two are n0's until you choose
    ("Waiting on the user").
- **PH24, the proof.**
  - A one-hour automated run through a deliberately bad network (delay, loss,
    stalls, relay and gateway restarts, floods) in the release checks: no lost
    or repeated typing without a warning, no stuck state, steady memory, ten
    phones at once.
  - "Copy Connection Details" on the phone: the last 100 connection events,
    with no terminal text, so a user's report can be acted on (there are no
    analytics).
  - The user's hands-on rows on a real iPhone.
  - **Built** (`PhoneSoakTests`, `ConnectionLog`; PHONE.md, "Checks" and "When
    someone reports a problem"); the hour runs on GitHub's runners with each
    release's tests. The hands-on is the user's. It found two faults: the
    notice that typing may be lost went away with the next key that arrived, often
    within a second (it now stays 5 s at least); and on GitHub's Macs a removed phone
    never heard why, as the reason was only in the connection's closing words (it now
    comes on the phone's stream).

## Left out, to keep it simple

Several Macs on one phone, starting or merging tasks from the phone, typing
prediction, resending typing, notifications while the app is closed.

## Waiting on the user

- **Go through the checklist's "Noon for iPhone" rows on a real iPhone**,
  cellular included. It is the most useful single check, and it doesn't wait
  for this sprint.
- **The default relay for everyone.** Recommended: Noon's own
  relay as the main one, n0's public relay as the spare. Noon's relay is one
  small server whose free tier covers 1 GB sent a month ($0.12 a GB after
  that), so real use needs a budget.
- **Outside testers after Stage 1.** Recommended: builds already on phones
  keep their old behaviour until updated, so PH16 and PH17 matter most before
  others install it.
