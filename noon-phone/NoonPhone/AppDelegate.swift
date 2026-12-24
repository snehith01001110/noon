import NoonPhoneKit
import Observation
import SwiftUI
import UIKit
import UserNotifications

/// The screens open over the task list, by task ID.
@MainActor @Observable
final class PhoneNavigation {
    var path: [String] = []
    /// From a notification, the live card or a link.
    func open(_ task: String) { if path.last != task { path = [task] } }
}

/// PN1: what iOS says outside the screens: Apple's token, a tapped notification. It owns the
/// connection, since iOS also starts the app with no screen at all.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let client = NoonClient(log: ConnectionLog(defaults: .standard))
    let navigation = PhoneNavigation()
    let lock = PhoneLock()
    private(set) lazy var notifications = PhoneNotifications(client: client)

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        let center = NotificationCenter.default
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(cover), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(uncover), name: UIScene.didActivateNotification, object: nil)
        notifications.begin()
        return true
    }

    // UIKit takes the app switcher snapshot just after backgrounding. Cover
    // the window synchronously, above presentations and without a transition.
    private final class Cover: UIView {}

    @objc private func cover(_ note: Notification) {
        guard let scene = note.object as? UIWindowScene else { return }
        for window in scene.windows where !window.isHidden {
            let cover = window.subviews.first { $0 is Cover } ?? Cover(frame: window.bounds)
            cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cover.backgroundColor = UIColor(Theme.background)
            cover.accessibilityViewIsModal = true
            window.addSubview(cover)
        }
    }

    @objc private func uncover(_ note: Notification) {
        guard let scene = note.object as? UIWindowScene else { return }
        for window in scene.windows {
            for cover in window.subviews where cover is Cover { cover.removeFromSuperview() }
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        notifications.gotToken(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        notifications.noToken(error)
    }

    // With completion handlers, not async: UIKit wants them called on the main thread, and
    // an async method's end wherever it likes.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let task = notification.request.content.userInfo["task"] as? String
        DispatchQueue.main.async {
            // The task on screen says it itself.
            let onScreen = MainActor.assumeIsolated { !self.lock.locked && task != nil && self.navigation.path.last == task }
            done(onScreen ? [] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let task = response.notification.request.content.userInfo["task"] as? String
        DispatchQueue.main.async {
            if let task { MainActor.assumeIsolated { self.navigation.open(task) } }
            done()
        }
    }
}
