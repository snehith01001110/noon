import AtlasCore
import SwiftUI

// The map canvas's view modifiers (moved out of WorkspaceCanvasView.swift by UI7) and
// its per-update cache.

/// Shows content laid out for the end of a camera move where the camera is now, each
/// frame, without laying it out again: scaled and moved, or, with `place` (where content
/// that keeps its size, like a project's header, sits for a viewport), only moved to
/// where `place` puts it for the camera now, so its placement rules apply every frame.
struct CameraTransform: ViewModifier {
    let camera: WorkspaceCanvasView.CameraMove?
    let viewSize: GraphSize
    var place: ((WorkspaceViewport) -> CGPoint)?
    func body(content: Content) -> some View {
        // Always the same view, so starting and ending a move keeps the content's state.
        TimelineView(.animation(paused: camera == nil)) { timeline in
            if let place {
                let offset = camera.map { camera -> CGSize in
                    let now = place(camera.viewport(at: timeline.date, viewSize: viewSize)), end = place(camera.to)
                    return CGSize(width: now.x - end.x, height: now.y - end.y)
                } ?? .zero
                content.offset(offset)
            } else {
                content.transformEffect(camera?.transform(at: timeline.date, viewSize: viewSize) ?? .identity)
            }
        }
    }
}

/// Places a hover card beside `anchor` (canvas points): below it, or above it when
/// there is more room there, and inside the canvas horizontally.
struct MapHoverPlacement: ViewModifier {
    let anchor: CGRect
    let width: CGFloat
    let canvas: CGSize
    func body(content: Content) -> some View {
        let below = canvas.height - anchor.maxY >= anchor.minY
        let x = max(8, min(anchor.minX, canvas.width - width - 8))
        content.fixedSize(horizontal: false, vertical: true)
            .padding(.leading, x)
            .frame(width: max(canvas.width, x + width), height: max(0, below ? canvas.height - anchor.maxY - 6 : anchor.minY - 6),
                   alignment: below ? .topLeading : .bottomLeading)
            .offset(y: below ? anchor.maxY + 6 : 0)
    }
}

/// UI7: the canvas's per-update cache. Its body runs on every camera tick (the live
/// camera is canvas state), so what it derives from the store is made once per
/// publication of the store or a sub-model (`generation`, counted from
/// `AtlasStore.anyChange`, objectWillChange before the change lands,
/// so the next body pass makes it again) or change of an input the store doesn't
/// publish (the key's other fields), and reused by the ticks between. A reference,
/// so counting and caching never invalidate the view themselves.
final class CanvasMemo {
    struct Key: Equatable {
        let generation: Int
        let liveTick: Int
        let collapsed: Set<String>
        let scope: CanvasScope
        /// XP3: what several projects are packed to (a saved row width, else the
        /// window's shape): a fit that re-packs them moves the tokens too.
        let packing: Double
        /// AG-R2's runtime touches: an `@Observable` the store doesn't republish.
        let lastTouches: [String: ArchitectureTouch]
    }
    var generation = 0
    private var key: Key?
    private var stored: Any?

    func value<T>(_ key: Key, make: () -> T) -> T {
        if self.key == key, let value = stored as? T { return value }
        let value = make()
        self.key = key; stored = value
        return value
    }
}

/// A camera move on the map: where it goes and how it eases.
extension WorkspaceCanvasView {
    struct CameraMove {
        let scope: CanvasScope
        let from: WorkspaceViewport
        let to: WorkspaceViewport
        let start: Date
        let duration: Double
        /// How fast the move starts (the eased fraction's slope at 0, at most 3): above 0,
        /// it carries on the speed of the move it replaces instead of starting from rest.
        var initialSlope = 0.0
        let id = UUID()

        private func time(_ date: Date) -> Double { min(1, max(0, date.timeIntervalSince(start) / duration)) }
        /// The eased fraction: ease in and out from rest, or ease out from `initialSlope`.
        func eased(at date: Date) -> Double {
            let t = time(date)
            if initialSlope > 0 { return initialSlope * (t - 2 * t * t + t * t * t) + 3 * t * t - 2 * t * t * t }
            return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        }
        /// The zoom speed now, in natural log of scale per second (positive zooming in).
        func zoomRate(at date: Date) -> Double {
            let t = time(date)
            guard t < 1, from.scale > 0, to.scale > 0 else { return 0 }
            let slope = initialSlope > 0 ? initialSlope * (1 - 4 * t + 3 * t * t) + 6 * t - 6 * t * t
                : t < 0.5 ? 12 * t * t : 12 * (1 - t) * (1 - t)
            return slope * log(to.scale / from.scale) / duration
        }
        /// Where the camera is at `date`.
        func viewport(at date: Date, viewSize: GraphSize) -> WorkspaceViewport {
            from.interpolated(to: to, fraction: eased(at: date), viewSize: viewSize)
        }
        /// Maps a view laid out for `to` to where the camera is at `date`.
        func transform(at date: Date, viewSize: GraphSize) -> CGAffineTransform {
            let now = viewport(at: date, viewSize: viewSize).normalized, end = to.normalized
            let k = now.scale / end.scale
            return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: (end.x - now.x) * now.scale, ty: (end.y - now.y) * now.scale)
        }
    }
}
