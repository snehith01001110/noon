import AtlasCore
import Foundation

/// PL15: the Help window's documents and where it is. One for the app: the menus,
/// the welcome screen and an error's "Learn More" all open the same window at a
/// section (`show`), through `openWindow(id: HelpModel.windowID)`.
@MainActor final class HelpModel: ObservableObject {
    static let shared = HelpModel()
    static let windowID = "help"
    /// The bundled documents, in the sidebar's order.
    nonisolated static let names = ["NOON_HELP", "MAP_GUIDE", "THIRD_PARTY_NOTICES"]

    @Published var selection: String?
    @Published var query = ""
    /// A heading inside the selected section to scroll to (an anchor).
    @Published var scrollTarget: String?
    private(set) lazy var documents: [HelpDocument] = load()
    private let load: () -> [HelpDocument]

    /// The app's resources by default; the off-screen renders pass the repository's files.
    init(load: @escaping () -> [HelpDocument] = HelpModel.bundled) { self.load = load }

    nonisolated static func bundled() -> [HelpDocument] {
        names.compactMap { name in
            guard let url = Bundle.main.url(forResource: name, withExtension: "md"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return HelpDocument(name: name, markdown: text)
        }
    }

    var section: HelpSection? {
        let all = documents.flatMap(\.sections)
        return all.first { $0.id == selection } ?? all.first
    }

    /// Opens `document` at `anchor` (a section's or a heading's), else at its first page.
    func show(document: String = "NOON_HELP", anchor: String? = nil) {
        guard let target = documents.first(where: { $0.name == document }) else { return }
        let section = anchor.flatMap(target.section(forAnchor:)) ?? target.sections.first
        query = ""
        selection = section?.id
        scrollTarget = anchor == section?.anchor ? nil : anchor
    }

    /// A link in a page: another section, or the system's for the web and mail.
    func follow(_ url: URL, from document: String) -> Bool {
        switch HelpLink.resolve(url, from: document, documents: documents) {
        case .section(let name, let anchor): show(document: name, anchor: anchor); return true
        case .external, .unresolved: return false
        }
    }
}
