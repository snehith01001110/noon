import CoreGraphics
import Foundation

/// How long this Mac's mouse and keyboard have rested, whatever app is in front.
enum MacUse {
    static var idle: TimeInterval {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }
    /// Someone is at it: used within the last minute.
    static var recent: Bool { idle < 60 }
}
