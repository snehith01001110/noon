import Foundation

// PH8: the Mac's record of Noon for iPhone's pairings over iroh
// (docs/PHONE_ANYWHERE_SPRINT.md), kept in the data folder as `phones-v1.json` and
// `phone-link-v1.json` (the relay). Plain state with no I/O but load and save, so its
// rules are tested without the app.

/// A phone paired with this Mac, as Settings lists it.
public struct PairedPhone: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public let pairedAt: Date
    public var lastSeen: Date?
    /// False until the phone presented the QR code's secret; a pairing never finished
    /// is removed.
    public var confirmed: Bool
    /// The phone's endpoint ID (its iroh key), once it paired. A confirmed row without
    /// one is a phone paired over SSH by a Noon before PH8, dropped at load (PH10).
    public var endpoint: String?
    /// The relays it dials are gone from this Mac, so it can't find it: it must pair again.
    public var needsPairing: Bool?
    /// PH23: the relays it dials, as it last said; nil for one from before that, which
    /// dials the main one.
    public var relays: PhoneRelays?

    public init(id: String, name: String, pairedAt: Date, lastSeen: Date? = nil, confirmed: Bool,
                endpoint: String? = nil, needsPairing: Bool? = nil, relays: PhoneRelays? = nil) {
        self.id = id; self.name = name; self.pairedAt = pairedAt; self.lastSeen = lastSeen
        self.confirmed = confirmed; self.endpoint = endpoint; self.needsPairing = needsPairing; self.relays = relays
    }

    /// Paired, with its key known, and not told to pair again: the gateway lets it in.
    public var canConnect: Bool { confirmed && endpoint != nil && needsPairing != true }
}

public struct PhoneLinkBook: Equatable, Sendable {
    public var phones: [PairedPhone] = []
    /// The main relay, and the spare (PH23), which a phone tries when the main one doesn't
    /// answer. Nil until the first pairing picks them, or the user names their own.
    public var relay: String?
    public var spare: String?
    /// The main relay when it's one the user chose in Settings (the spare is then theirs
    /// too, or none); nil for Noon's default ones.
    public var customRelay: String?

    public init(phones: [PairedPhone] = [], relay: String? = nil, spare: String? = nil, customRelay: String? = nil) {
        self.phones = phones; self.relay = relay; self.spare = spare; self.customRelay = customRelay
    }

    public var relays: PhoneRelays? { relay.map { PhoneRelays(main: $0, spare: spare) } }

    /// The most relays the gateway keeps (`MOST_RELAYS` in noon-phone/link/src/gateway.rs).
    static let mostRelays = 4

    /// What the gateway keeps: the main relay, the spare, and those that phones which
    /// haven't heard of them yet still dial.
    public var gatewayRelays: [String] {
        guard var kept = relays?.all else { return [] }
        for phone in phones where phone.canConnect {
            guard let dials = dialled(by: phone)?.all, !reached(dials, through: kept) else { continue }
            kept += dials
        }
        return Array(kept.prefix(Self.mostRelays))
    }

    private func dialled(by phone: PairedPhone) -> PhoneRelays? { phone.relays ?? relay.map { PhoneRelays(main: $0) } }

    private func reached(_ dials: [String], through kept: [String]) -> Bool {
        !Set(dials.map(PhoneRelays.address)).isDisjoint(with: kept.map(PhoneRelays.address))
    }

    /// The phones the gateway lets in: endpoint ID → phone ID.
    public var allowed: [String: String] {
        var allowed: [String: String] = [:]
        for phone in phones where phone.canConnect {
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
        customRelay == nil && !phones.contains(where: \.canConnect)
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
        // Whether it kept the code's spare too, it says once it's told (`relaysToTell`).
        phones[at].relays = relay.map { PhoneRelays(main: $0) }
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

    /// The Mac moves to these relays. A phone still dials the ones it knows, which the
    /// gateway therefore keeps, until it says it has the new ones (`heard`). Only a phone
    /// for whose relays there's no more room must pair again.
    public mutating func move(to relays: PhoneRelays) {
        for index in phones.indices where phones[index].canConnect { phones[index].relays = dialled(by: phones[index]) }
        relay = relays.main; spare = relays.spare
        let kept = gatewayRelays
        for index in phones.indices where phones[index].canConnect && !reached(phones[index].relays?.all ?? [], through: kept) {
            phones[index].needsPairing = true
        }
    }

    /// What this phone has yet to be told: this Mac's relays, when it dials others.
    public func relaysToTell(_ id: String) -> PhoneRelays? {
        guard let phone = phones.first(where: { $0.id == id }), dialled(by: phone) != relays else { return nil }
        return relays
    }

    /// The phone has these relays now. False: they aren't this Mac's (any more).
    @discardableResult
    public mutating func heard(_ relays: PhoneRelays, by id: String) -> Bool {
        guard relays.main == relay, let index = phones.firstIndex(where: { $0.id == id }) else { return false }
        phones[index].relays = relays
        return true
    }

    /// The phones paired over iroh that can still connect: the ones to tell of a new relay.
    public var reachablePhones: Set<String> {
        Set(phones.filter(\.canConnect).map(\.id))
    }

    // MARK: Files

    private struct LinkFile: Codable {
        var relay: String?
        var spare: String?
        var customRelay: String?
    }

    static let phonesFile = "phones-v1.json", linkFile = "phone-link-v1.json"

    /// PH17: a file that is there but can't be read now (its disk, its permissions).
    /// Whoever holds the book must not save over it.
    public struct Unreadable: LocalizedError {
        public let why: String
        public var errorDescription: String? { "Noon can’t read its list of paired iPhones, so none can connect. It keeps trying. \(why)" }
    }

    /// The saved book, and what was damaged in it, in words (nil: nothing was). A phone
    /// paired over SSH (confirmed, no endpoint) is left out: Noon for iPhone no longer
    /// uses SSH (PH10).
    ///
    /// PH17: a missing file is an empty list, but one that can't be read throws, so it is
    /// never taken for an empty list and saved over. A file whose text is damaged is
    /// copied aside first; what can be read of it is kept. (No older copy is restored:
    /// it could bring back a phone the user removed.)
    public static func read(from folder: URL, now: Date = Date()) throws -> (book: PhoneLinkBook, damage: String?) {
        var book = PhoneLinkBook()
        var damaged = false, lostRelay = false
        // Both read before either is set aside: a retry copies nothing twice.
        let phones = try contents(phonesFile, in: folder), link = try contents(linkFile, in: folder)
        if let data = phones {
            let rows = try? JSONDecoder().decode([Row].self, from: data)
            if rows == nil || rows!.contains(where: { $0.phone == nil }) {
                try setAside(phonesFile, in: folder, now: now)
                damaged = true
            }
            book.phones = (rows ?? []).compactMap(\.phone).filter { !$0.confirmed || $0.endpoint != nil }
        }
        if let data = link {
            if let link = try? JSONDecoder().decode(LinkFile.self, from: data) {
                book.relay = link.relay; book.spare = link.spare; book.customRelay = link.customRelay
            } else {
                try setAside(linkFile, in: folder, now: now)
                damaged = true; lostRelay = true
            }
        }
        // The relay is gone (its file damaged or deleted): the phones dial one this Mac no
        // longer knows, so they must pair again rather than wait for it.
        if book.relay == nil {
            for index in book.phones.indices where book.phones[index].canConnect {
                book.phones[index].needsPairing = true
                damaged = true
            }
        }
        let words = "Noon’s list of paired iPhones was damaged. An iPhone that can’t connect needs to be paired again."
        return (book, damaged ? words + (lostRelay ? " If you use your own relay, enter it again." : "") : nil)
    }

    /// One row of the list; nil when it can't be read, so the others still can.
    private struct Row: Decodable {
        let phone: PairedPhone?
        init(from decoder: Decoder) throws { phone = try? PairedPhone(from: decoder) }
    }

    /// nil when there is no such file.
    private static func contents(_ name: String, in folder: URL) throws -> Data? {
        do { return try Data(contentsOf: folder.appendingPathComponent(name)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return nil }
        catch { throw Unreadable(why: error.localizedDescription) }
    }

    /// Copies a damaged file to `<name>-damaged-<time>.json` before it's saved over.
    private static func setAside(_ name: String, in folder: URL, now: Date) throws {
        let copy = "\(name.dropLast(5))-damaged-\(Int(now.timeIntervalSince1970)).json"
        do {
            try FileManager.default.copyItem(at: folder.appendingPathComponent(name), to: folder.appendingPathComponent(copy))
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
        } catch { throw Unreadable(why: error.localizedDescription) }
    }

    public func save(to folder: URL) throws {
        let encoder = JSONEncoder()
        try encoder.encode(phones).write(to: folder.appendingPathComponent(Self.phonesFile), options: [.atomic])
        try encoder.encode(LinkFile(relay: relay, spare: spare, customRelay: customRelay))
            .write(to: folder.appendingPathComponent(Self.linkFile), options: [.atomic])
    }

    /// A relay address the user typed: https (or http, for a relay on this network),
    /// with a host and nothing after it. Returns it as the gateway takes it.
    public static func relayAddress(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed.contains("://") ? trimmed : "https://\(trimmed)"),
              url.scheme == "https" || url.scheme == "http", let host = url.host, !host.isEmpty,
              url.fragment == nil, url.user == nil, url.path.isEmpty || url.path == "/" else { return nil }
        var text = "\(url.scheme!)://\(host)"
        if let port = url.port { text += ":\(port)" }
        text += "/"
        // PH11: a relay that lets in only Noon's clients takes `?token=` (noon-link's
        // rule: 1–256 letters, digits and -._~), sent to it as a bearer token.
        if let query = url.query {
            guard query.hasPrefix("token="), Self.validToken(String(query.dropFirst(6))) else { return nil }
            text += "?" + query
        }
        return text
    }

    static func validToken(_ token: String) -> Bool {
        (1...256).contains(token.utf8.count)
            && token.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5a) || ($0 >= 0x61 && $0 <= 0x7a) || "-._~".utf8.contains($0) }
    }
}
