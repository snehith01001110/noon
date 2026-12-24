import ActivityKit
import NoonPhoneKit
import Observation
import UIKit
import UserNotifications

// PN1: this phone's notifications (docs/PHONE.md, "Notifications"): what the user chose,
// Apple's tokens for it, and the live card. The Mac is given the whole of it (`push`) each
// time it changes, and sends them from then on, while this app is closed too.

@MainActor @Observable
final class PhoneNotifications {
    /// When an agent finishes, needs you or hits an error, the phone calls you: by the live
    /// card, or an ordinary notification when there's none.
    var alerts: Bool { didSet { settings.set(alerts, forKey: "noon.push.alerts"); if alerts { askForToken() } else { turnedOff = true }; changed() } }
    /// The live card while agents work.
    var card: Bool { didSet { settings.set(card, forKey: "noon.push.card"); if !card { turnedOff = true; endCards() }; changed() } }
    /// The task list's offer was answered.
    private(set) var offered: Bool { didSet { settings.set(offered, forKey: "noon.push.offered") } }
    /// Nil until the system says.
    private(set) var permission: UNAuthorizationStatus?
    private(set) var cardsAllowed = ActivityAuthorizationInfo().areActivitiesEnabled
    /// Apple gave no token, in its words.
    private(set) var problem: String?

    @ObservationIgnored private let client: NoonClient
    @ObservationIgnored private let settings = UserDefaults.standard
    // Kept across launches: the Mac is told everything each time, and a launch in the
    // background has something to say before Apple has repeated its tokens.
    @ObservationIgnored private var alertToken: String? { didSet { settings.set(alertToken, forKey: "noon.push.alertToken") } }
    @ObservationIgnored private var startToken: String? { didSet { settings.set(startToken, forKey: "noon.push.startToken") } }
    /// The card on screen, and its token.
    @ObservationIgnored private var cardID: String?
    @ObservationIgnored private var cardToken: String?
    @ObservationIgnored private var followed: Set<String> = []
    /// When each card was first seen (seconds since 1970), by its ID.
    @ObservationIgnored private var since: [String: Int] { didSet { settings.set(since, forKey: "noon.push.cards") } }
    /// The user swiped the card away: no new one until the agents were all done.
    @ObservationIgnored private var swipedAway: Bool { didSet { settings.set(swipedAway, forKey: "noon.push.swipedAway") } }
    /// Switched off since the app started: the Mac must hear that too.
    @ObservationIgnored private var turnedOff = false
    @ObservationIgnored private var active = false

    init(client: NoonClient) {
        self.client = client
        alerts = settings.bool(forKey: "noon.push.alerts")
        card = settings.bool(forKey: "noon.push.card")
        offered = settings.bool(forKey: "noon.push.offered")
        alertToken = settings.string(forKey: "noon.push.alertToken")
        startToken = settings.string(forKey: "noon.push.startToken")
        since = settings.dictionary(forKey: "noon.push.cards") as? [String: Int] ?? [:]
        swipedAway = settings.bool(forKey: "noon.push.swipedAway")
    }

    /// Settings, like the pairing, can't be read before the phone's first unlock.
    private func readSettings() {
        guard !offered, settings.bool(forKey: "noon.push.offered") else { return }
        offered = true
        alertToken = alertToken ?? settings.string(forKey: "noon.push.alertToken")
        startToken = startToken ?? settings.string(forKey: "noon.push.startToken")
        alerts = settings.bool(forKey: "noon.push.alerts")
        card = settings.bool(forKey: "noon.push.card")
    }

    /// At every launch, the ones in the background included (iOS starts the app so when
    /// the Mac started a card).
    func begin() {
        PhonePushKey.forgetKeychains()
        client.onPairingEnded = { [weak self] in self?.pairingEnded() }
        client.onPaired = { [weak self] in self?.changed() }
        // One card: the newest stays. One not seen before is newer than any that was.
        let cards = Activity<NoonActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        since = since.filter { id, _ in cards.contains { $0.id == id } }
        if let newest = cards.max(by: { since[$0.id] ?? .max < since[$1.id] ?? .max }) {
            followed.formUnion(cards.map(\.id)); followed.remove(newest.id)
            follow(newest)
        }
        Task { for await activity in Activity<NoonActivityAttributes>.activityUpdates { follow(activity) } }
        Task {
            for await allowed in ActivityAuthorizationInfo().activityEnablementUpdates { cardsAllowed = allowed; changed() }
        }
        if #available(iOS 17.2, *) {
            Task {
                for await token in Activity<NoonActivityAttributes>.pushToStartTokenUpdates {
                    startToken = PhonePushRegistration.token(token)
                    changed()
                }
            }
        }
        if alerts { askForToken() }
        changed()
    }

    func setActive(_ active: Bool) {
        self.active = active
        if active {
            readSettings()
            Task { await readPermission() }
        } else {
            // Something the Mac hasn't heard yet.
            deliver(leaving: true)
        }
    }

    // MARK: Choosing

    /// The offer in the task list: both, once the system's question is answered.
    func turnOn() async {
        offered = true
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
        await readPermission()
        alerts = granted
        card = true
        tasksChanged()
    }

    func decline() { offered = true }

    /// The Alerts switch: the system asks the first time only.
    func setAlerts(_ on: Bool) async {
        offered = true
        if on { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        await readPermission()
        alerts = on
    }

    private func readPermission() async {
        let now = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard now != permission else { return }
        permission = now
        if alerts, now != .denied { askForToken() }
        changed()
    }

    // MARK: Tokens

    private func askForToken() { UIApplication.shared.registerForRemoteNotifications() }

    func gotToken(_ data: Data) { problem = nil; alertToken = PhonePushRegistration.token(data); changed() }
    func noToken(_ error: Error) { problem = error.localizedDescription }

    private func registration() -> PhonePushRegistration {
        let sandbox = Self.sandbox
        guard client.pairing != nil, alerts || card, let key = PhonePushKey.make() else {
            return PhonePushRegistration(key: Data(count: 32), sandbox: sandbox)
        }
        let cards = card && cardsAllowed
        return PhonePushRegistration(key: key, sandbox: sandbox, alert: alerts && permission != .denied ? alertToken : nil,
                                     start: cards ? startToken : nil, card: cards ? cardToken : nil,
                                     since: cards && cardToken != nil ? cardID.flatMap { since[$0] } : nil,
                                     install: swipedAway ? nil : Self.install)
    }

    /// iOS puts the app in a folder of another name with each installation and update.
    private static let install = Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent

    private func changed() {
        client.setPush(registration())
        if !active { deliver() }
    }

    /// Gives the Mac what it hasn't heard, while iOS lets the app run in the background.
    private func deliver(leaving: Bool = false) {
        let app = UIApplication.shared
        guard alerts || card || turnedOff, leaving || app.applicationState == .background else { return }
        let work = Task { await client.deliverPush() }
        let id = app.beginBackgroundTask(withName: "Noon notifications") { work.cancel() }
        Task { await work.value; app.endBackgroundTask(id) }
    }

    /// A development build's tokens are Apple's test server's. Builds from TestFlight and the
    /// App Store carry no profile.
    static let sandbox: Bool = {
        #if targetEnvironment(simulator)
        return true
        #else
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1),
              let key = text.range(of: "<key>aps-environment</key>") else { return false }
        return text[key.upperBound...].prefix(80).contains("<string>development</string>")
        #endif
    }()

    // MARK: The live card

    /// While the app is open it starts the card; from its first token on, the Mac writes
    /// it. It begins without the tasks' names: whether they may show is the Mac's setting.
    /// With a Mac too old to write one there's no card: it would never change or go.
    func tasksChanged() {
        if client.pushUnanswered { endCards(); changed(); return }
        guard active, card, cardsAllowed, client.hasHeardFromMac, client.pushAnswered else { return }
        let now = PhoneCard(mac: client.macName ?? "Mac", tasks: client.tasks, titles: false)
        if now.isIdle { swipedAway = false; return }
        guard cardID == nil, !swipedAway, let key = PhonePushKey.make(),
              let state = NoonActivityAttributes.ContentState(now, key: key),
              let started = try? Activity.request(attributes: NoonActivityAttributes(),
                                                  content: ActivityContent(state: state, staleDate: Date().addingTimeInterval(20 * 60)),
                                                  pushType: .token) else { return }
        follow(started)
    }

    private func follow(_ activity: Activity<NoonActivityAttributes>) {
        guard activity.activityState == .active || activity.activityState == .stale,
              followed.insert(activity.id).inserted else { return }
        // One card: a new one, started by the Mac after the old one's eight hours, takes its place.
        let id = activity.id
        cardID = id; cardToken = nil
        // The swipe was about an earlier one.
        if swipedAway { swipedAway = false }
        since = [id: since[id] ?? Int(Date().timeIntervalSince1970)]
        for other in Activity<NoonActivityAttributes>.activities where other.id != id {
            Task { await other.end(nil, dismissalPolicy: .immediate) }
        }
        guard card else { endCards(); return }
        if let token = activity.pushToken { gotCard(token, id) }
        Task { for await token in activity.pushTokenUpdates { gotCard(token, id) } }
        Task {
            for await state in activity.activityStateUpdates where state == .ended || state == .dismissed {
                guard cardID == id else { break }
                if state == .dismissed { swipedAway = true }
                cardID = nil; cardToken = nil
                changed()
            }
        }
    }

    private func gotCard(_ token: Data, _ id: String) {
        guard cardID == id else { return }
        cardToken = PhonePushRegistration.token(token)
        changed()
    }

    /// iOS may keep a rendered card until the Mac next sends something. Replace
    /// it even if the phone is offline, and clear earlier banners with names.
    func previewsChanged(hideNames: Bool) {
        if hideNames { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
        endCards()
        changed()
        tasksChanged()
    }

    private func endCards() {
        cardID = nil; cardToken = nil
        for activity in Activity<NoonActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    /// The old Mac's card goes, and a new key makes sure nothing it still sends can be read
    /// here. `onPaired` says when there's another.
    private func pairingEnded() {
        endCards()
        PhonePushKey.reset()
        swipedAway = false
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
}
