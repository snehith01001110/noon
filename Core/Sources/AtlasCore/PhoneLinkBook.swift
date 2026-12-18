import Foundation

// PH8: the Mac's record of Noon for iPhone's pairings over iroh
// (docs/PHONE_ANYWHERE_SPRINT.md), kept in the data folder as `phones-v1.json` (the
// SSH-era file, whose rows still decode) and `phone-link-v1.json` (the relay). Plain
// state with no I/O but load and save, so its rules are tested without the app.

/// A phone paired with this Mac, as Settings lists it.
public struct PairedPhone: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public let pairedAt: Date
    public var lastSeen: Date?
    /// False until the phone presented the QR code's secret (an SSH-era phone: until
    /// it swapped in its own key); a pairing never finished is removed.
    public var confirmed: Bool
    /// The phone's endpoint ID (its iroh key). Nil for a phone paired over SSH.
    public var endpoint: String?
    /// The relay changed while it wasn't connected, so it can't find this Mac: it
    /// must pair again.
    public var needsPairing: Bool?

    public init(id: String, name: String, pairedAt: Date, lastSeen: Date? = nil, confirmed: Bool,
                endpoint: String? = nil, needsPairing: Bool? = nil) {
        self.id = id; self.name = name; self.pairedAt = pairedAt; self.lastSeen = lastSeen
        self.confirmed = confirmed; self.endpoint = endpoint; self.needsPairing = needsPairing
    }

    /// Paired over iroh (PH8 on); false for an SSH-era pairing.
    public var overLink: Bool { endpoint != nil }
}

public struct PhoneLinkBook: Equatable, Sendable {
    public var phones: [PairedPhone] = []
    /// The relay the gateway keeps, and every phone paired since it was set dials.
    public var relay: String?
    /// The relay the user chose in Settings; nil for Noon's default.
    public var customRelay: String?

    public init(phones: [PairedPhone] = [], relay: String? = nil, customRelay: String? = nil) {
        self.phones = phones; self.relay = relay; self.customRelay = customRelay
    }

    /// The phones the gateway lets in: endpoint ID → phone ID.
    public var allowed: [String: String] {
        var allowed: [String: String] = [:]
        for phone in phones where phone.confirmed && phone.needsPairing != true {
            if let endpoint = phone.endpoint { allowed[endpoint] = phone.id }
        }
        return allowed
    }

    /// The gateway runs while a phone is paired over iroh or a pairing is open.
    public func wantsGateway(pairingOpen: Bool) -> Bool {
        pairingOpen || !reachablePhones.isEmpty
    }

    /// Whether the relay may be measured again before this pairing: only while no
    /// phone depends on the one pinned (PH6's review: a later pairing reuses it).
    public var mayPickRelay: Bool {
        customRelay == nil && !phones.contains { $0.overLink && $0.confirmed && $0.needsPairing != true }
    }

    public mutating func beginPairing(id: String, now: Date) {
        phones.append(PairedPhone(id: id, name: "iPhone", pairedAt: now, confirmed: false))
    }

    /// The gateway said a phone presented the open pairing's secret. Nil for a phone
    /// this book doesn't know (a pairing cancelled meanwhile).
    @discardableResult
    public mutating func paired(phone id: String, endpoint: String) -> PairedPhone? {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return nil }
        // One phone, one pairing: a phone that pairs again replaces its older row.
        phones.removeAll { $0.id != id && $0.endpoint == endpoint }
        let at = phones.firstIndex { $0.id == id } ?? index
        phones[at].confirmed = true
        phones[at].endpoint = endpoint
        phones[at].needsPairing = nil
        return phones[at]
    }

    /// Removes a pairing never finished.
    public mutating func cancel(id: String) {
        phones.removeAll { $0.id == id && !$0.confirmed }
    }

    public mutating func remove(id: String) {
        phones.removeAll { $0.id == id }
    }

    public mutating func seen(id: String, device: String, at now: Date) {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return }
        phones[index].lastSeen = now
        if !device.isEmpty { phones[index].name = device }
    }

    /// A new relay is pinned. The phones in `heard` confirmed they took it
    /// (`relay_heard`) and keep their pairing; every other phone over iroh must pair
    /// again, since it would dial the old relay (PH8's review: a phone told but not
    /// answering, suspended for example, would be stranded). Returns the ones kept.
    @discardableResult
    public mutating func relayChanged(to relay: String, heard: Set<String>) -> [String] {
        guard relay != self.relay else { return [] }
        self.relay = relay
        var kept: [String] = []
        for index in phones.indices where phones[index].overLink && phones[index].confirmed && phones[index].needsPairing != true {
            if heard.contains(phones[index].id) { kept.append(phones[index].id) } else { phones[index].needsPairing = true }
        }
        return kept
    }

    /// The phones paired over iroh that can still connect: the ones to tell of a new relay.
    public var reachablePhones: Set<String> {
        Set(phones.filter { $0.overLink && $0.confirmed && $0.needsPairing != true }.map(\.id))
    }

    // MARK: Files

    private struct LinkFile: Codable {
        var relay: String?
        var customRelay: String?
    }

    public static func load(from folder: URL) -> PhoneLinkBook {
        var book = PhoneLinkBook()
        if let data = try? Data(contentsOf: folder.appendingPathComponent("phones-v1.json")),
           let phones = try? JSONDecoder().decode([PairedPhone].self, from: data) {
            book.phones = phones
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("phone-link-v1.json")),
           let link = try? JSONDecoder().decode(LinkFile.self, from: data) {
            book.relay = link.relay; book.customRelay = link.customRelay
        }
        return book
    }

    public func save(to folder: URL) throws {
        let encoder = JSONEncoder()
        try encoder.encode(phones).write(to: folder.appendingPathComponent("phones-v1.json"), options: [.atomic])
        try encoder.encode(LinkFile(relay: relay, customRelay: customRelay))
            .write(to: folder.appendingPathComponent("phone-link-v1.json"), options: [.atomic])
    }

    /// A relay address the user typed: https (or http, for a relay on this network),
    /// with a host and nothing after it. Returns it as the gateway takes it.
    public static func relayAddress(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"),
              url.scheme == "https" || url.scheme == "http", let host = url.host, !host.isEmpty,
              url.query == nil, url.fragment == nil, url.user == nil, url.path.isEmpty || url.path == "/" else { return nil }
        var text = "\(url.scheme!)://\(host)"
        if let port = url.port { text += ":\(port)" }
        return text + "/"
    }
}
