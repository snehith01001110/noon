import AtlasCore
import Foundation
import Observation

/// One changed file of one task (Changes' scroll, its diff, its scroll position).
struct ReviewFileKey: Hashable {
    let sessionID: String
    let fileID: String
}

/// PL8: what Changes' scroll draws for one file: its patch, parsed once per new reply
/// (off the main actor, `InspectionReply`), the unchanged stretches opened by a click,
/// and whether its bar is closed. Each file's section observes only its own.
@MainActor @Observable final class PatchSection {
    let key: ReviewFileKey
    private(set) var file: PatchFile?
    private(set) var rows: [PatchRow] = []
    /// PL9: the same, side by side.
    private(set) var pairedRows: [PatchRow] = []
    private(set) var error: String?
    /// The patch said it was cut at the runtime's 256 KiB.
    private(set) var truncated = false
    /// Unchanged lines opened, by the hunk they come before (new-side text).
    private(set) var opened: [Int: [String]] = [:]
    /// A stretch being read for opening.
    private(set) var opening: Set<Int> = []
    var closed = false
    @ObservationIgnored private(set) var patch = ""
    @ObservationIgnored private(set) var cost = 0
    /// The file's Changes entry when this patch was read (status and counts): a new
    /// entry means the patch is read again at once, else every 30 s.
    @ObservationIgnored var readFor: String?
    init(key: ReviewFileKey) { self.key = key }

    func publish(_ diff: FileDiff, file: PatchFile) {
        guard diff.patch != patch || error != nil || diff.truncated != truncated else { return }
        patch = diff.patch; truncated = diff.truncated; error = nil
        self.file = file
        cost = diff.patch.utf8.count * 3
        // Lines may have moved: opened stretches are read again on a click.
        opened = [:]; opening = []
        rows = PatchRow.rows(file, opened: opened)
        pairedRows = PatchRow.rows(file, opened: opened, paired: true)
    }
    func fail(_ message: String) { if error != message { error = message } }
    func beginOpening(_ hunk: Int) { opening.insert(hunk) }
    func open(_ hunk: Int, lines: [String]) {
        opening.remove(hunk)
        guard let file else { return }
        opened[hunk] = lines
        rows = PatchRow.rows(file, opened: opened)
        pairedRows = PatchRow.rows(file, opened: opened, paired: true)
    }
    func failOpening(_ hunk: Int) { opening.remove(hunk) }
    /// Drops the parsed patch (cache pressure); it is read again when shown.
    func evict() { file = nil; rows = []; pairedRows = []; patch = ""; cost = 0; opened = [:]; readFor = nil }
}

/// One drawn row of a file's patch.
enum PatchRow: Identifiable, Equatable {
    /// "42 unchanged lines" before hunk `hunk`.
    case gap(PatchGap)
    /// An opened unchanged line (new-side and old-side numbers).
    case unchanged(hunk: Int, index: Int, old: Int, new: Int, text: String)
    case header(hunk: Int, text: String)
    case line(hunk: Int, index: Int, PatchLine)
    /// PL9: a side-by-side row.
    case pair(hunk: Int, index: Int, PatchPair)

    var id: String {
        switch self {
        case .gap(let gap): "g\(gap.hunk)"
        case .unchanged(let hunk, let index, _, _, _): "u\(hunk).\(index)"
        case .header(let hunk, _): "h\(hunk)"
        case .line(let hunk, let index, _): "l\(hunk).\(index)"
        case .pair(let hunk, let index, _): "p\(hunk).\(index)"
        }
    }

    static func rows(_ file: PatchFile, opened: [Int: [String]], paired: Bool = false) -> [PatchRow] {
        var rows: [PatchRow] = []
        rows.reserveCapacity(file.lineCount + file.hunks.count * 2)
        for (index, hunk) in file.hunks.enumerated() {
            if let gap = file.gap(before: index) {
                if let lines = opened[index] {
                    for (offset, text) in lines.enumerated() {
                        rows.append(.unchanged(hunk: index, index: offset, old: gap.oldStart + offset, new: gap.newStart + offset, text: text))
                    }
                } else {
                    rows.append(.gap(gap))
                }
            }
            // A hunk's row names the function or section Git found; without one the
            // fold or the change itself starts the hunk.
            if !hunk.section.isEmpty { rows.append(.header(hunk: index, text: hunk.section)) }
            if paired {
                for (offset, pair) in hunk.pairs.enumerated() { rows.append(.pair(hunk: index, index: offset, pair)) }
            } else {
                for (offset, line) in hunk.lines.enumerated() { rows.append(.line(hunk: index, index: offset, line)) }
            }
        }
        return rows
    }
}

/// ⌥↓ ⌥↑ (change) and ⌥⇧↓ ⌥⇧↑ (file) in Changes.
enum ChangesStep: Equatable, Sendable {
    case nextChange, previousChange, nextFile, previousFile
}

/// PL8: every changed file's section, which are on screen (they are read every 3 s
/// while shown), and the requests the scroll answers (a file clicked in the outline, a
/// key). Kept per runtime connection with its review model.
@MainActor @Observable final class ChangesPatchModel {
    @ObservationIgnored private var sections: [ReviewFileKey: PatchSection] = [:]
    @ObservationIgnored private var order: [ReviewFileKey] = []
    /// On screen, by task (a set: a bar appearing twice is still one file).
    @ObservationIgnored private(set) var shown: [String: Set<String>] = [:]
    /// KB7: the scrolls that show it: a diff can be in two parts of the split editor.
    @ObservationIgnored private var viewers: [ReviewFileKey: Set<UUID>] = [:]
    /// The scroll's files in order, by task, so reads go to the files on screen top first.
    @ObservationIgnored private var listed: [String: [String]] = [:]
    /// A request the scroll answers: go to a file, or take a step.
    private(set) var request: Request?
    /// The file at the top of the scroll, by task (the outline marks it).
    private(set) var current: [String: String] = [:]
    @ObservationIgnored private var serial = 0
    /// Parsed patches kept at once; the least recently used past it are dropped.
    static let cacheBytes = 48 * 1024 * 1024

    enum Target: Equatable { case file(String), step(ChangesStep) }
    /// `within`: only for the scroll with this file, of a task's several diffs in sight.
    struct Request: Equatable { let serial: Int; let sessionID: String; let target: Target; var within: String? }

    func section(_ key: ReviewFileKey) -> PatchSection {
        if let section = sections[key] { touch(key); return section }
        let section = PatchSection(key: key)
        sections[key] = section; order.append(key)
        return section
    }
    func existing(_ key: ReviewFileKey) -> PatchSection? { sections[key] }

    func setShown(_ key: ReviewFileKey, _ isShown: Bool, by viewer: UUID) {
        if isShown { viewers[key, default: []].insert(viewer) } else { viewers[key]?.remove(viewer) }
        if viewers[key]?.isEmpty == true { viewers[key] = nil }
        var files = shown[key.sessionID] ?? []
        if viewers[key] != nil { files.insert(key.fileID) } else { files.remove(key.fileID) }
        shown[key.sessionID] = files.isEmpty ? nil : files
    }
    func isShown(_ key: ReviewFileKey) -> Bool { shown[key.sessionID]?.contains(key.fileID) == true }
    func setListed(_ fileIDs: [String], sessionID: String) { if listed[sessionID] != fileIDs { listed[sessionID] = fileIDs } }
    /// The open files of `sessionID` on screen, in the scroll's order (a closed file's
    /// bar shows, but nothing of it needs reading). No cap: what is on screen is what a
    /// pane holds, and each is read only when due (`schedulePatches`).
    func shownFiles(_ sessionID: String) -> [String] {
        guard let files = shown[sessionID] else { return [] }
        let order = listed[sessionID] ?? []
        return (order + files.subtracting(order).sorted()).filter { files.contains($0) && sections[ReviewFileKey(sessionID: sessionID, fileID: $0)]?.closed != true }
    }

    func publish(_ diff: FileDiff, file: PatchFile, key: ReviewFileKey) {
        section(key).publish(diff, file: file)
        trim()
    }
    func fail(_ key: ReviewFileKey, message: String) { existing(key)?.fail(message) }

    func go(to fileID: String, sessionID: String) { serial += 1; request = Request(serial: serial, sessionID: sessionID, target: .file(fileID)) }
    func step(_ step: ChangesStep, sessionID: String, within fileID: String? = nil) {
        serial += 1; request = Request(serial: serial, sessionID: sessionID, target: .step(step), within: fileID)
    }
    func setCurrent(_ fileID: String?, sessionID: String) {
        guard current[sessionID] != fileID else { return }
        current[sessionID] = fileID
    }

    /// Forgets the tasks that are gone.
    func reconcile(sessionIDs: Set<String>) {
        guard sections.keys.contains(where: { !sessionIDs.contains($0.sessionID) }) else { return }
        sections = sections.filter { sessionIDs.contains($0.key.sessionID) }
        order = order.filter { sessionIDs.contains($0.sessionID) }
        shown = shown.filter { sessionIDs.contains($0.key) }
        viewers = viewers.filter { sessionIDs.contains($0.key.sessionID) }
        listed = listed.filter { sessionIDs.contains($0.key) }
        current = current.filter { sessionIDs.contains($0.key) }
    }

    private func touch(_ key: ReviewFileKey) {
        if order.last != key, let index = order.firstIndex(of: key) { order.remove(at: index); order.append(key) }
    }
    /// The least recently used sections not on screen give back their patches.
    private func trim() {
        var total = sections.values.reduce(0) { $0 + $1.cost }
        for key in order where total > Self.cacheBytes {
            guard let section = sections[key], section.cost > 0, !isShown(key) else { continue }
            total -= section.cost
            section.evict()
        }
    }
}
