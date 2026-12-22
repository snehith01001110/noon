#if os(iOS)
import ActivityKit
import Foundation

/// PN1: the live card on the Lock Screen and in the Dynamic Island. Noon's push server
/// names this type (`attributes-type`) when it starts one, and sends only `sealed`: a
/// `PhoneCard` that this phone's key opens. Renaming either breaks cards on older apps.
public struct NoonActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        public var sealed: String
        public init(sealed: String) { self.sealed = sealed }

        public init?(_ card: PhoneCard, key: Data) {
            guard let sealed = PhonePushSeal.seal(card, key: key, for: .card) else { return nil }
            self.sealed = sealed
        }

        /// Nil when it was sealed for another pairing, or the phone hasn't been unlocked yet.
        /// Drawing the card runs this where iOS allows no Keychain (`PhonePushKey`).
        public var card: PhoneCard? {
            PhonePushKey.load().flatMap { PhonePushSeal.open(PhoneCard.self, from: sealed, key: $0, for: .card) }
        }
    }
    public init() {}
}
#endif
