import Foundation
import Testing
@testable import AtlasCore

/// UI7: a pan writes the store once, when it rests, not on every tick.
@Test func canvasLiveCameraWritesTheStoreOncePerMove() {
    var state = WorkspaceState()
    var camera = CanvasLiveCamera()
    var writes = 0
    func write() { if let (scope, viewport) = camera.commit(stored: state.viewportByScope[.allProjects]) { state.viewportByScope[scope] = viewport; writes += 1 } }
    let scope = CanvasScope.allProjects
    #expect(camera.current(scope: scope, stored: nil) == nil)
    for tick in 1...120 {
        camera.move(to: WorkspaceViewport(x: Double(tick), y: 0, scale: 1), scope: scope, stored: state.viewportByScope[scope])
        #expect(camera.current(scope: scope, stored: state.viewportByScope[scope]) == WorkspaceViewport(x: Double(tick), y: 0, scale: 1))
    }
    #expect(writes == 0 && camera.pending)
    write()
    #expect(writes == 1 && state.viewportByScope[scope] == WorkspaceViewport(x: 120, y: 0, scale: 1) && !camera.pending)
    write()
    #expect(writes == 1, "nothing moved since")
    // The next move continues from the store's value, which is the live one.
    camera.move(to: WorkspaceViewport(x: 121, y: 0, scale: 1), scope: scope, stored: state.viewportByScope[scope])
    write()
    #expect(writes == 2 && state.viewportByScope[scope]?.x == 121)
}

/// UI7: Reset Layout or a forgotten scope changes the store; the stored camera wins.
@Test func canvasLiveCameraYieldsToTheStoreChangedElsewhere() {
    var camera = CanvasLiveCamera()
    let scope = CanvasScope.allProjects
    let saved = WorkspaceViewport(x: 5, y: 5, scale: 1)
    camera.move(to: WorkspaceViewport(x: 9, y: 9, scale: 2), scope: scope, stored: saved)
    #expect(camera.current(scope: scope, stored: saved)?.x == 9)
    // Forgotten (nil) or reset: the live camera is no longer shown.
    #expect(camera.current(scope: scope, stored: nil) == nil)
    let reset = WorkspaceViewport(x: 0, y: 0, scale: 0.5)
    #expect(camera.current(scope: scope, stored: reset) == reset)
    // A move after that starts from the new stored value.
    camera.move(to: WorkspaceViewport(x: 1, y: 1, scale: 0.5), scope: scope, stored: reset)
    #expect(camera.committed == reset && camera.current(scope: scope, stored: reset)?.x == 1)
    // A commit due after the store was reset again writes nothing back over it.
    #expect(camera.commit(stored: nil) == nil && camera.current(scope: scope, stored: nil) == nil && !camera.pending)
}

/// UI7: another scope never shows this scope's live camera; switching starts over.
@Test func canvasLiveCameraKeepsScopesApart() {
    var camera = CanvasLiveCamera()
    let all = CanvasScope.allProjects, one = CanvasScope.project("p")
    camera.move(to: WorkspaceViewport(x: 3, y: 0, scale: 1), scope: all, stored: nil)
    #expect(camera.current(scope: one, stored: nil) == nil)
    let pending = camera.commit(stored: nil)
    #expect(pending?.scope == all && pending?.viewport.x == 3)
    camera.move(to: WorkspaceViewport(x: 7, y: 0, scale: 1), scope: one, stored: nil)
    #expect(camera.scope == one && camera.current(scope: all, stored: WorkspaceViewport(x: 3, y: 0, scale: 1))?.x == 3)
    // Non-finite input is normalized as the store would.
    camera.move(to: WorkspaceViewport(x: .nan, y: 0, scale: .infinity), scope: one, stored: nil)
    #expect(camera.viewport == WorkspaceViewport(x: .nan, y: 0, scale: .infinity).normalized)
}

/// UI7 review: a first pan in a scope with no saved camera, then Reset Layout within
/// the commit's delay: dropped, nothing is written back.
@Test func canvasLiveCameraDropsAPendingFirstMove() {
    var camera = CanvasLiveCamera()
    camera.move(to: WorkspaceViewport(x: 4, y: 0, scale: 1), scope: .allProjects, stored: nil)
    #expect(camera.pending)
    camera.drop()
    #expect(!camera.pending && camera.commit(stored: nil) == nil && camera.current(scope: .allProjects, stored: nil) == nil)
}
