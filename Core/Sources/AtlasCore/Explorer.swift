import Foundation

// WB2: the sidebar's Explorer. One section per folder the user can browse without
// starting a task: the scoped project's checkout (with All projects, one per project),
// then every running task's workspace and the selected task's, and a root a "Reveal in
// Explorer" asked for. Each section is a file tree; its expanded folders are saved per
// root in `workbench-v1.json` (`WorkbenchState.explorerExpanded`).

/// One Explorer section: whose files, and whether it starts open.
public struct ExplorerRoot: Identifiable, Equatable, Sendable {
    public let root: FilesRoot
    /// Open until the user closes it: the scoped (or only) project, the selected task, a
    /// revealed root. Other sections start closed.
    public let defaultOpen: Bool
    public var id: FilesRoot { root }
    public init(root: FilesRoot, defaultOpen: Bool) { self.root = root; self.defaultOpen = defaultOpen }
}

public enum ExplorerSections {
    /// At most this many open sections are read (listed every 5 s while the Explorer
    /// shows); an open section past them says to close another.
    public static let maximumRead = 6

    /// The sections in order: projects (the scoped one; with All projects every project,
    /// with a set the shown ones, in the navigator's order), then tasks (running ones,
    /// oldest first, and the selected one; with a project scope or a set only the shown
    /// projects' running tasks), then a
    /// revealed root not already listed. Archived tasks and workspaces removed by
    /// Workspace Cleanup are never listed (a running task's can't be removed).
    /// XP9: `copies`, each running task's copies of other projects, listed after it.
    public static func roots(scope: CanvasScope, projectIDs: [String], sessions: [SessionRecord], selectedSessionID: String?,
                             revealed: FilesRoot?, cleaned: Set<String>, copies: [String: [SessionRecord]] = [:]) -> [ExplorerRoot] {
        let known = Set(projectIDs.map { $0.lowercased() })
        var result: [ExplorerRoot] = []
        var seen: Set<FilesRoot> = []
        func add(_ root: FilesRoot, open: Bool) {
            guard seen.insert(root).inserted else { return }
            result.append(ExplorerRoot(root: root, defaultOpen: open))
        }
        let scoped: String? = scope.only.map { $0.lowercased() }.flatMap { known.contains($0) ? $0 : nil }
        // A set lists its shown projects as All projects lists all (XP1).
        let shown: [String] = { if case .projects = scope { return projectIDs.filter(scope.shows) }; return projectIDs }()
        if let scoped {
            add(.project(scoped), open: true)
        } else {
            for id in shown { add(.project(id.lowercased()), open: shown.count == 1) }
        }
        let listed = sessions.filter { !$0.isArchived && !cleaned.contains($0.id) }
        let shownIDs = Set(shown.map { $0.lowercased() })
        let running = listed.filter { session in
            let project = session.projectID.lowercased()
            return session.state.isActive && (scoped.map { project == $0 } ?? shownIDs.contains(project))
        }.sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
        for session in running {
            add(.session(session.id), open: session.id == selectedSessionID)
            for copy in copies[session.id] ?? [] where !cleaned.contains(copy.id) { add(.session(copy.id), open: false) }
        }
        if let selectedSessionID, listed.contains(where: { $0.id == selectedSessionID }) {
            add(.session(selectedSessionID), open: true)
        }
        if let revealed {
            switch revealed {
            case .project(let id): if known.contains(id.lowercased()) { add(.project(id.lowercased()), open: true) }
            case .session(let id): if listed.contains(where: { $0.id == id }) { add(revealed, open: true) }
            case .computer: break
            }
        }
        return result
    }

    /// Whether a section is open: the user's choice, else its default.
    public static func isOpen(_ section: ExplorerRoot, overrides: [FilesRoot: Bool]) -> Bool {
        overrides[section.root] ?? section.defaultOpen
    }

    /// The open sections that are read: the first `maximumRead` in order.
    public static func readRoots(_ sections: [ExplorerRoot], overrides: [FilesRoot: Bool]) -> [FilesRoot] {
        Array(sections.filter { isOpen($0, overrides: overrides) }.prefix(maximumRead).map(\.root))
    }
}
