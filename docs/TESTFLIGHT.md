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

- **Encryption** (answered NO in the app's Info.plist, so it isn't asked for each build).
  The app uses standard published algorithms (TLS 1.3 and QUIC, through iroh) in addition
  to Apple's own. Leave France out of the
  app's countries for now: offering it there with this needs a French declaration.
  Apple also says a yearly self-classification report to the U.S. government may be due.
- **App privacy: declare Device ID,** for App Functionality, not linked to the user, not
  for tracking; `PrivacyInfo.xcprivacy` says the same. Give this answer in App Store
  Connect before the next upload. Noon itself has no account, analytics or ads, and what
  is typed and shown goes between the iPhone and its Mac, encrypted from end to end. But:
  - the relay sees both devices' IP addresses, their device keys, connection times and how
    much data passes. Older Macs can use n0's public relays. The first App Store release
    is planned with two Noon-operated relays. Verify the production relay logs and
    retention before submitting the privacy answers;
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
> runs on the user's other computers over SSH. Terminal commands run on those
> computers. Tap **Try a Demo** on the pairing screen to try sample tasks offline.
>
> To try it: install Noon on an Apple silicon Mac with macOS 27, open Settings →
> iPhone → Pair iPhone…, and scan the code with the app. In Noon, add any Git
> repository, start a task, and open it on the iPhone. The attached video shows each
> step.

The video is the maintainer's to record: pairing, the task list, typing to an agent.

## App Store listing draft

[AS1][as1] settled the store name, iPhone-only release, France deferral, and version.
[AS2][as2] deploys the two Noon-operated relays and verifies the facts needed for App Privacy.
Verify the support URL from [AS4][as4] when submitting.
The maintainer enters the final values when running [AS7][as7].

| Field | Enter |
| --- | --- |
| Name | Noon for Coding Agents |
| Subtitle | A terminal for your Mac |
| Primary language | English (U.S.) |
| Primary category | Developer Tools |
| Secondary category | Leave blank |
| Copyright | 2026 Snehith Nayak |
| Keywords | terminal,mac,ssh,remote,console,developer,live activity,notifications |
| Support URL | <https://thenoonlight.com/support/> |
| Marketing URL | <https://thenoonlight.com/> |
| Privacy policy URL | <https://thenoonlight.com/privacy/> |
| Version | 1.0.0 (build 3) |
| Devices | iPhone |
| Availability | Exclude France for this release. |
| Version release | Manually release this version |
| App Preview | Leave blank. Send the pairing video as an App Review attachment. |
| What's New | Omit for the first App Store version. |

**Promotional text**

> See which tasks are working, which need you, and which are done. Open a task's terminal and reply from your iPhone.

**Description**

> Requires a Mac running Noon 0.7.0 or later, available as a separate download at thenoonlight.com. Keep Noon open and your Mac awake and online.
>
> See the tasks running in Noon on your Mac. Find the ones waiting for input, open a terminal to read the output, and type a reply from your iPhone. Follow Claude Code or Codex tasks, including tasks Noon runs on your own computers over SSH.
>
> Turn on notifications to see when a task needs you, finishes, or runs into an error. A Live Activity can show what your agents are doing without opening the app.
>
> Pair by scanning the code shown in Noon for Mac. Your iPhone can connect on the same network or away from home. There is no Noon account to create. Tap Try a Demo to explore sample tasks before pairing.

### App privacy and age rating

The draft [app privacy answers][apple-privacy] declare **Device ID** for **App Functionality**,
with **No** for linked to the user's identity and **No** for tracking. This matches the current
manifest. Both production relay services send warnings to persistent, rotating system logs.
Warnings can include abbreviated endpoint IDs. The spare host also logs blocked connection
addresses at the firewall. The relay has no per-connection access log or metrics listener.
Confirm the final App Store Connect declarations before submission. Older Macs may use n0's
public relays. The app's Info.plist answers the encryption question ("Your declarations", above).
The maintainer enters EU trader status if distributing in the EU.

Proposed answers for [Apple's age-rating questionnaire][apple-age]. The terminal displays
output from the user's own Mac. Its links open in the system browser. The shipped demo
contains only bundled sample text. The maintainer confirms the answers before submission.

| Questionnaire area | Proposed answers |
| --- | --- |
| In-app controls | Parental controls and age assurance: No. |
| Capabilities | Unrestricted web access, broad user-generated content, social media, user-to-user messaging/chat, shared location and advertising: No. |
| Mature themes | Profanity/crude humor, horror/fear and alcohol/tobacco/drug references: None. Dating and relationships: No. |
| Medical or wellness | Medical/treatment information: None. Health/wellness topics: No. |
| Sexuality or nudity | Mature/suggestive themes, sexual content or nudity, and graphic sexual content or nudity: None. |
| Violence | Cartoon/fantasy, realistic, prolonged realistic violence and guns/weapons: None. |
| Chance-based activities | Simulated gambling and contests: None. Gambling and loot boxes: No. |
| Rating selection | Use Apple's calculated rating. Use no Kids Category designation or higher override. |

### App Review information

Enter the maintainer's name, email and international-format phone number in the private
contact fields. Set **Sign-in required** to **No**. Attach the maintainer's pairing video.

**Review notes**

> Noon for iPhone is a developer terminal companion for Noon on a Mac the user owns. There are no Noon accounts or purchases. The iPhone displays terminal output and sends input. Commands and coding agents execute on the user's own computers.
>
> On the pairing screen, tap Try a Demo. Open Review the example settings, tap the terminal, type y and press Return. The terminal shows Demo input received. The task list and terminal are backed by sample data in the app and work offline. Use Leave Demo to return to pairing.
>
> For live pairing, install Noon from https://thenoonlight.com/ on an Apple silicon Mac running macOS 27. In Noon on the Mac, open Settings → iPhone → Pair iPhone. Scan the code with Noon for iPhone. With a disposable Git repository in Noon, start a task on the Mac, then open it on the iPhone and type in its terminal. Keep the Mac awake and Noon open. The attached video shows pairing, opening a task and typing to its agent.

If App Review asks about guideline 4.2.7 or 4.2.3, explain that Noon renders the text and
controls of a terminal in its native iPhone interface. It can pair on the same LAN or reach the
paired Mac over the internet. Noon's optional relay carries encrypted traffic between those
devices. The offline demo exercises the task list and terminal without the Mac download.

### Screenshots

Use the offline demo and keep its Demo label in the image. For iPhone, use the large
Dynamic Island portrait slot at **1320 × 2868** pixels. Recheck [Apple's screenshot sizes][apple-sizes]
at submission. The off-screen proofs use the demo data and render the task rows and terminal
transcript independently of the live navigation and terminal views. Use this order and these
captions with the corresponding screens from the release build for the final assets.

| Image | Show | Caption |
| --- | --- | --- |
| 1 | Demo task list with Needs input, Working and Finished visible | See which tasks need you |
| 2 | Review the example settings terminal after entering `y` | Reply in the task's terminal |

Build and version information come from the archive approved in AS7. See [Apple's
version fields][apple-version] for the current limits and required fields.

[as1]: https://github.com/snehith01001110/noon/issues/216
[as2]: https://github.com/snehith01001110/noon/issues/217
[as4]: https://github.com/snehith01001110/noon/issues/219
[as7]: https://github.com/snehith01001110/noon/issues/222
[apple-age]: https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/
[apple-privacy]: https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/
[apple-sizes]: https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
[apple-version]: https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/
