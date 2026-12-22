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
    let client = NoonClient()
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

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let task = notification.request.content.userInfo["task"] as? String
        // The task on screen says it itself.
        return await MainActor.run { task != nil && navigation.path.last == task } ? [] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let task = response.notification.request.content.userInfo["task"] as? String else { return }
        await MainActor.run { navigation.open(task) }
    }
}
