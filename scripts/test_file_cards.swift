import AppKit
import AtlasCore
import Combine
import SwiftUI

// FC1: file cards off screen. What a redraw costs with 120 cards, what a hidden map
// builds, and where a file card's selection, Open and Back lead.

private struct FixtureFailure: Error, CustomStringConvertible { let description: String }
private func check(_ value: Bool, _ message: String) throws { if !value { throw FixtureFailure(description: message) } }

@MainActor private func window(_ view: NSView, width: CGFloat, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView!.layoutSubtreeIfNeeded()
    return window
}
@MainActor private func settle(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    view.layoutSubtreeIfNeeded()
    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: rep) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
}

/// What the canvas varies: the hovered and selected card, the camera's transform, other
/// redraw causes (an agent's activity), and whether a file's tab hides the map.
@MainActor private final class Canvas: ObservableObject {
    @Published var hovered: String?
    @Published var selected: [UInt8]?
    @Published var zoom = 1.0
    @Published var unrelated = 0
    @Published var hidden = false
}

/// The canvas's file-card layer, as `WorkspaceCanvasView.fileCards` lays it out: each
/// card at its displayed size and offset, the layer transformed during a camera move.
private struct Layer: View {
    @ObservedObject var canvas: Canvas
    let grid: ArchitectureFileGrid
    let scale: Double
    var body: some View {
        let _ = canvas.unrelated
        ZStack(alignment: .topLeading) {
            if !canvas.hidden {
                ForEach(grid.cells, id: \.file.id) { cell in
                    ArchitectureFileCardView(file: cell.file, scale: scale * grid.scale, selected: canvas.selected == cell.file.rawPath,
                                             hovered: canvas.hovered == cell.file.id)
                        .equatable()
                        .frame(width: cell.rect.width * scale, height: cell.rect.height * scale)
                        .offset(x: cell.rect.x * scale, y: cell.rect.y * scale)
                }
                if let overflow = grid.overflow {
                    ArchitectureFileOverflowView(count: overflow.count, scale: scale, hovered: false)
                        .frame(width: overflow.rect.width * scale, height: overflow.rect.height * scale)
                        .offset(x: overflow.rect.x * scale, y: overflow.rect.y * scale)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transformEffect(CGAffineTransform(scaleX: canvas.zoom, y: canvas.zoom))
    }
}

@MainActor private func drawing() throws {
    let files = (0..<200).map { index -> ArchitectureFileGrid.File in
        let path = "Sources/Feature/File\(index).swift"
        return ArchitectureFileGrid.File(id: Data(path.utf8).base64EncodedString(), path: path, rawPath: Array(path.utf8),
                                         name: "File\(index).swift", source: index % 3 != 0)
    }
    let size = ArchitectureFileGrid.groupSize(fileCount: 450)
    let grid = ArchitectureFileGrid(frame: SceneRect(x: 0, y: 0, width: size.width, height: size.height), files: files, total: 450)
    try check(grid.cells.count == 120 && grid.overflow?.count == 330, "120 cards and the overflow card")
    let canvas = Canvas()
    let scale = 0.7
    ArchitectureFileCardView.bodies = 0
    var started = Date()
    let host = NSHostingView(rootView: Layer(canvas: canvas, grid: grid, scale: scale))
    let shown = window(host, width: size.width * scale, height: size.height * scale)
    defer { shown.close() }
    settle(host)
    let first = Date().timeIntervalSince(started)
    try check(ArchitectureFileCardView.bodies >= 120, "every card drawn once at first: \(ArchitectureFileCardView.bodies)")

    func cost(_ change: () -> Void) -> (bodies: Int, seconds: Double) {
        ArchitectureFileCardView.bodies = 0
        let started = Date()
        change(); settle(host)
        return (ArchitectureFileCardView.bodies, Date().timeIntervalSince(started))
    }
    // Hover moves from card to card: only the cards whose look changes.
    let a = grid.cells[5].file, b = grid.cells[6].file
    let hoverIn = cost { canvas.hovered = a.id }
    try check(hoverIn.bodies <= 1, "hovering one card evaluated \(hoverIn.bodies) cards")
    let hoverMove = cost { canvas.hovered = b.id }
    try check(hoverMove.bodies <= 2, "moving the hover evaluated \(hoverMove.bodies) cards")
    let select = cost { canvas.selected = b.rawPath }
    try check(select.bodies <= 1, "selecting a card evaluated \(select.bodies) cards")
    // A redraw for something else (an agent's activity) and a camera move's frames: none.
    let other = cost { canvas.unrelated += 1 }
    try check(other.bodies == 0, "an unrelated redraw evaluated \(other.bodies) cards")
    var frames = 0
    started = Date()
    for step in 1...30 { frames += cost { canvas.zoom = 1 + Double(step) / 60 }.bodies }
    let zoomTime = Date().timeIntervalSince(started)
    try check(frames == 0, "a camera move's 30 frames evaluated \(frames) cards")
    // Behind a file's tab: no card is built, whatever changes.
    _ = cost { canvas.hidden = true }
    var hiddenBodies = 0
    for step in 0..<5 { hiddenBodies += cost { canvas.unrelated += 1; canvas.hovered = grid.cells[step].file.id }.bodies }
    try check(hiddenBodies == 0, "the hidden map evaluated \(hiddenBodies) cards")
    let back = cost { canvas.hidden = false }
    try check(back.bodies >= 120, "back on its tab every card is drawn again: \(back.bodies)")
    print(String(format: "PASS 120 file cards: first draw %.0f ms; hover %d/%d, select %d, unrelated %d, 30 zoom frames %d bodies (%.0f ms with drawing); hidden %d",
                 first * 1000, hoverIn.bodies, hoverMove.bodies, select.bodies, other.bodies, frames, zoomTime * 1000, hiddenBodies))
}

/// A file card's selection shows the Map tab and its details; Open (double-click,
/// Return, the inspector) opens the document's tab; Back brings the map forward again
/// with the file still open; the selection goes with its project.
@MainActor private func selection() throws {
    let workspace = WorkspaceModel()
    workspace.update(projectIDs: ["p"], sessions: [])
    let path = Array("Sources/Feature/File3.swift".utf8)
    let file = WorkspaceSelection.file(projectID: "p", entityID: "folder", path: path)
    let document = WorkbenchDocument.file(.project("p"), fileID: Data(path).base64EncodedString())
    workspace.showFile(projectID: "p", path: Array("README.md".utf8))
    workspace.select(file)
    try check(workspace.workbench.active == .map, "selecting a file card shows the Map tab")
    try check(workspace.hasDetailSelection && workspace.detailContent == .selection(file), "its details show")
    workspace.showFile(projectID: "p", path: path)
    try check(workspace.workbench.active == document && workspace.state.selection == file, "Open shows the file's tab, the card stays selected")
    let back = workspace.mapRequests.back
    workspace.requestMap(.back)
    try check(workspace.workbench.active == .map && workspace.mapRequests.back == back + 1 && workspace.workbench.state.files.contains(document),
              "Back returns to the map, the document stays open")
    workspace.clearMapSelection()
    try check(workspace.state.selection == .none, "clicking empty map clears it")
    workspace.select(file)
    workspace.update(projectIDs: [], sessions: [])
    try check(workspace.state.selection == .none, "the selection goes with its project")
    print("PASS a file card's selection: Map tab and details; Open shows its tab; Back returns to the map; cleared with its project")
}

@main
struct FileCardFixtures {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try drawing()
            try selection()
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
