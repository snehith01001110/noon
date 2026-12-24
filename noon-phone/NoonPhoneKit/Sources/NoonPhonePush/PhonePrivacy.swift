import Foundation

/// Local to this phone, even when another Mac is paired. Both extensions read it
/// for each delivery, including pushes already in flight when the user chose it.
public struct PhonePrivacy: Codable, Equatable, Sendable {
    public var hideNames = false
    public var requireUnlock = false

    public init() {}

    private static func file() throws -> URL {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PhonePushKey.group)
        #if targetEnvironment(simulator)
        // Unsigned builds have no App Group.
        let folder = group ?? URL.applicationSupportDirectory
        #else
        guard let folder = group else { throw CocoaError(.fileReadNoPermission) }
        #endif
        return folder.appendingPathComponent("noon-privacy.json")
    }

    public static func load() throws -> Self { try read(file()) }
    public func save() throws { try write(Self.file()) }

    static func read(_ url: URL) throws -> Self {
        do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return Self() }
    }

    func write(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// When settings can't be read, keep only the generic words from the push server.
    public static var showsDetails: Bool { (try? load().hideNames) == false }
}

extension PhoneCard {
    /// Keep only counts. Even the status in a row can be text from the Mac.
    public func preview(showDetails: Bool) -> PhoneCard {
        guard !showDetails else { return self }
        return PhoneCard(mac: "", working: working, waiting: waiting, rows: [],
                         finished: finished ?? 0, failed: failed ?? 0)
    }

    var previewHeadline: String {
        guard mac.isEmpty, topic == .waiting else { return headline }
        return number == nil ? "An agent needs your attention" : "agents need your attention"
    }
}
