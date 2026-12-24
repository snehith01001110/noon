import NoonPhonePush
import UserNotifications

/// PN1: opens an alert before the phone shows it. Noon's push server sends fixed words
/// ("An agent finished") and the sealed ones; without the key the fixed words stay.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest, withContentHandler done: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent,
              let sealed = content.userInfo["sealed"] as? String, let key = PhonePushKey.load(),
              let alert = PhonePushSeal.open(PhoneAlert.self, from: sealed, key: key, for: .alert)
        else { return done(request.content) }
        // Otherwise leave the server’s fixed title and event in place. The task
        // identifier still takes a tap to the right terminal after unlock.
        if PhonePrivacy.showsDetails {
            content.title = alert.title
            content.body = alert.body
        }
        content.threadIdentifier = alert.task
        content.userInfo = ["task": alert.task]
        done(content)
    }
}
