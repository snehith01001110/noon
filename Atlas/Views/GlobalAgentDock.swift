import AtlasCore
import SwiftUI

struct GlobalAgentDockItem: Identifiable, Hashable {
    enum Destination: Hashable {
        case session(String)
        case draft(String)
    }

    let destination: Destination
    let title: String
    let project: String
    let provider: String
    let status: String
    let symbol: String
    let isAttention: Bool
    let isActive: Bool
    let isFailure: Bool
    let outsideFocusedProject: Bool
    var changedFileCount: Int?
    var changesStale = false

    var detailStatus: String {
        status + (changedFileCount.map { " · \($0) \($0 == 1 ? "file" : "files")" } ?? "") + (changesStale ? " · changes stale" : "")
    }

    var id: String {
        switch destination {
        case .session(let value): "session:\(value)"
        case .draft(let value): "draft:\(value)"
        }
    }

    var sessionID: String? {
        if case .session(let value) = destination { value } else { nil }
    }

    var draftID: String? {
        if case .draft(let value) = destination { value } else { nil }
    }

    init(session: SessionRecord, project: String, outsideFocusedProject: Bool, changedFileCount: Int? = nil, changesStale: Bool = false) {
        destination = .session(session.id)
        title = session.title
        self.project = project
        self.outsideFocusedProject = outsideFocusedProject
        self.changedFileCount = changedFileCount; self.changesStale = changesStale
        provider = session.provider
        status = session.statusLabel
        isAttention = session.attention
        isActive = session.state.isActive
        isFailure = session.state == .failed || session.state == .interrupted || session.error != nil
            || (session.state == .running && session.agentState == "error")

        if session.attention {
            symbol = "exclamationmark.circle.fill"
        } else {
            switch session.state {
            case .preparing: symbol = "hourglass"
            case .running: symbol = session.agentState == "working" ? "arrow.triangle.2.circlepath" : "terminal"
            case .stopping: symbol = "stop.circle"
            case .stopped, .exited: symbol = "clock"
            case .failed, .interrupted: symbol = "exclamationmark.triangle.fill"
            }
        }
    }

    init(draft: TaskDraft, project: String) {
        destination = .draft(draft.id.uuidString.lowercased())
        title = draft.title
        self.project = project
        provider = draft.provider
        status = "Saved draft"
        symbol = "square.and.pencil"
        isAttention = false
        isActive = false
        isFailure = false
        outsideFocusedProject = false
    }

    #if DEBUG
    fileprivate init(fixtureID: String, title: String, project: String, provider: String, status: String,
                     symbol: String, attention: Bool = false, active: Bool = true, failure: Bool = false,
                     outsideFocusedProject: Bool = false) {
        destination = .session(fixtureID)
        self.title = title
        self.project = project
        self.provider = provider
        self.status = status
        self.symbol = symbol
        isAttention = attention
        isActive = active
        isFailure = failure
        self.outsideFocusedProject = outsideFocusedProject
    }
    #endif
}
