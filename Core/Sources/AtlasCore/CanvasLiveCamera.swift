import Foundation

/// UI7: the map's camera while it moves, apart from the saved workspace state. Every
/// trackpad tick wrote `WorkspaceState.viewportByScope`, which the store republishes,
/// so the whole window re-evaluated at 60–120 Hz. The canvas keeps the live camera
/// here and writes the store once the move rests (`commit`).
///
/// The store stays the truth for anything else: when its viewport for the live scope
/// changes from what this last committed (Reset Layout, a forgotten scope), the
/// stored one wins and the live one is dropped.
public struct CanvasLiveCamera: Equatable, Sendable {
    public private(set) var scope: CanvasScope?
    public private(set) var viewport: WorkspaceViewport?
    /// What the store held for `scope` when this took over, or what this last wrote.
    public private(set) var committed: WorkspaceViewport?
    public init() {}

    /// The camera for `scope`: the live one while the store still holds what this
    /// committed, else the stored one.
    public func current(scope: CanvasScope, stored: WorkspaceViewport?) -> WorkspaceViewport? {
        guard self.scope == scope, let viewport, stored == committed else { return stored }
        return viewport
    }

    /// Whether a move is waiting to be written.
    public var pending: Bool { viewport != nil && viewport != committed }

    /// Moves the live camera of `scope` (the store holding `stored`). A different scope,
    /// or a stored one changed elsewhere, starts over from the store: the caller
    /// commits a pending move of another scope first (`commit`).
    public mutating func move(to target: WorkspaceViewport, scope: CanvasScope, stored: WorkspaceViewport?) {
        if self.scope != scope || stored != committed {
            self.scope = scope
            committed = stored
        }
        viewport = target.normalized
    }

    /// Forgets the live camera without writing it (Reset Layout, a forgotten scope:
    /// a first pan's commit would otherwise find the store empty as it started).
    public mutating func drop() { scope = nil; viewport = nil; committed = nil }

    /// The viewport to write to the store (holding `stored` for this camera's scope), if
    /// the live one moved since the last write; afterwards the store is expected to hold
    /// it. A store changed elsewhere meanwhile (Reset Layout) wins: the move is dropped.
    public mutating func commit(stored: WorkspaceViewport?) -> (scope: CanvasScope, viewport: WorkspaceViewport)? {
        guard stored == committed else { viewport = nil; committed = stored; return nil }
        guard let scope, let viewport, viewport != committed else { return nil }
        committed = viewport
        return (scope, viewport)
    }
}
