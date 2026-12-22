import NoonPhoneKit
import Observation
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
    private(set) lazy var notifications = PhoneNotifications(client: client)

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        notifications.begin()
        return true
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
            let onScreen = MainActor.assumeIsolated { task != nil && self.navigation.path.last == task }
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
