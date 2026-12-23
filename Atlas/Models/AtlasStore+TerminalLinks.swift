import AtlasCore
import AtlasTerminal
import Foundation

// TL3: a file reference ⌘-clicked in a terminal opens in Noon's own editor. The text is
// the agent's (untrusted): it is only ever looked up and shown, never run, and no other
// app opens it.
@MainActor extension AtlasStore {
    func attachTerminalLinks() {
        terminalRegistry.onOpenLink = { [weak self] link in
            guard let self else { return }
            openTerminalLink(link, base: .session(link.terminalID), connection: connection(forSession: link.terminalID))
        }
        terminalPanel.registry.onOpenLink = { [weak self] link in
            guard let self, let tab = terminalPanel.tabs.first(where: { $0.id == link.terminalID }) else { return }
            openTerminalLink(link, base: .terminal(tab.id), connection: connection(for: .computer(tab.computer)))
        }
    }

    private func openTerminalLink(_ link: TerminalLink, base: FileLocateBase, connection: RuntimeConnection?) {
        guard let reference = TerminalFileReference(link: link.text, clicked: link.clicked) else { return }
        let computer = connection?.endpoint.hostID
        guard let connection, connection.ready, let client = connection.client else {
            link.say(TerminalLinkText.notConnected(host: computer.map { hostAliases[$0] ?? $0 }))
            return
        }
        guard connection.fileLocateAvailable else {
            link.say(TerminalLinkText.unavailable(host: computer.map { hostAliases[$0] ?? $0 }))
            return
        }
        // The last click wins: a slow answer never covers a newer one's file.
        terminalLinkClicks += 1
        let click = terminalLinkClicks
        Task { [weak self] in
            do {
                let found = try await client.locateFile(reference, base: base, computer: computer ?? "")
                guard let self, click == terminalLinkClicks else { return }
                if let refusal = show(found, reference: reference, computer: computer ?? "") { link.say(refusal) }
            } catch {
                guard let self, click == terminalLinkClicks else { return }
                link.say(error.localizedDescription)
            }
        }
    }

    /// Shows what was found; or why it can't be shown, in a sentence.
    private func show(_ found: LocatedFile?, reference: TerminalFileReference, computer: String) -> String? {
        guard let found else { return TerminalLinkText.missing(reference.shown) }
        // An archived task's or an unlisted project's tabs close by themselves.
        let browsed: Bool = switch found.root {
        case .session(let id): record(id).map { !$0.isArchived } ?? false
        case .project: rootPath(found.root) != nil
        case .computer: true
        }
        guard let place = browsed ? (root: found.root, rawPath: found.rawPath) : found.onComputer(computer) else {
            return TerminalLinkText.missing(found.path)
        }
        switch found.kind {
        case .file:
            workspace.showFile(root: place.root, path: place.rawPath)
            if let line = reference.candidates[found.candidate].line {
                let key = FilesKey(root: place.root, id: FilesNavigation.fileID(rawPath: place.rawPath))
                workspace.workbench.document(key).show(line: line, bytes: 0..<0)
            }
            return nil
        case .dir:
            guard !place.root.isReadOnly else { return TerminalLinkText.folder(shortPath(found.path, root: place.root)) }
            if place.rawPath.isEmpty { workspace.revealInExplorer(root: place.root) }
            else { workspace.revealInExplorer(root: place.root, path: place.rawPath) }
            return nil
        case .other: return TerminalLinkText.special(shortPath(found.path, root: place.root))
        }
    }
}
