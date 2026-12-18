import Foundation

/// PH9: what a scanned or pasted code is. Only version 3 (iroh) pairs; a version 2 code
/// (SSH, from a Noon before PH8) or anything else is refused with words.
public enum PairingCode: Equatable {
    case code(PhoneLinkPairing)
    case problem(String)

    public static let olderMac = "This code is from an older Noon on your Mac. Update Noon there, then show a new code in Settings → iPhone."
    public static let notNoon = "That isn’t a Noon pairing code."

    public init(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { self = .problem(Self.notNoon); return }
        self.init(url: url)
    }

    public init(url: URL) {
        if let link = PhoneLinkPairing(url: url) { self = .code(link); return }
        self = .problem(PhoneLinkPairing.version(of: url) == 2 ? Self.olderMac : Self.notNoon)
    }
}
