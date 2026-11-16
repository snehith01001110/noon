import AppKit
import QuartzCore
import AtlasCore
import SwiftUI

// PL8: Changes' whole-change scroll, measured off screen (scripts/measure_changes.sh).
// The real ChangesScrollView, ChangesPatchModel and PatchFile draw made-up patches;
// only the runtime is absent (each file's patch is published as a reply would be).

private struct Failure: Error, CustomStringConvertible { let description: String }

private func changed(_ path: String, status: String, added: Int, removed: Int) throws -> ChangedFile {
    let id = Data(path.utf8).base64EncodedString()
    let json: [String: Any] = ["id": status == "?" ? "untracked:" + id : id, "path": path, "status": status,
                               "additions": added, "deletions": removed, "binary": false]
    return try JSONDecoder().decode(ChangedFile.self, from: JSONSerialization.data(withJSONObject: json))
}
private func diff(_ file: ChangedFile, patch: String, spans: String?) throws -> FileDiff {
    var json: [String: Any] = ["session_id": "s", "file_id": file.id, "path": file.path, "patch": patch,
                               "binary": false, "truncated": false, "observed_at": 0]
    if let spans { json["highlights"] = spans }
    return try JSONDecoder().decode(FileDiff.self, from: JSONSerialization.data(withJSONObject: json))
}
/// A made-up patch of `added` and `removed` lines in hunks of 12 changes.
private func madeUp(_ path: String, added: Int, removed: Int) -> String {
    var text = "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n"
    var a = 0, r = 0, old = 1, new = 1
    while a < added || r < removed {
        let ra = min(6, removed - r), aa = min(6, added - a)
        text += "@@ -\(old),\(ra + 6) +\(new),\(aa + 6) @@ func step\(old)()\n"
        for i in 0..<3 { text += " let context\(old + i) = value(\(old + i))\n" }
        for i in 0..<ra { text += "-let total\(i) = price * count + \(r + i)\n" }
        for i in 0..<aa { text += "+let total\(i) = price * amount + \(a + i)\n" }
        for i in 0..<3 { text += " return context\(old + 3 + i)\n" }
        r += ra; a += aa; old += ra + 46; new += aa + 46
    }
    return text
}

@MainActor private final class Harness {
    let model = ChangesPatchModel()
    let files: [ChangedFile]
    let host: NSHostingView<AnyView>
    let window: NSWindow
    init(files: [ChangedFile], size: CGSize) {
        self.files = files
        host = NSHostingView(rootView: AnyView(ChangesScrollView(sessionID: "s", files: files, model: model, fontSize: 12)
            .frame(width: size.width, height: size.height).background(AtlasTheme.background)))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
    }
    func publish(_ patches: [String: (String, String?)]) throws {
        for file in files {
            guard let (patch, spans) = patches[file.path] else { continue }
            let value = try diff(file, patch: patch, spans: spans)
            let parsed = PatchFile.parse(value.patch, spans: value.highlights ?? [])
            model.publish(value, file: parsed, key: ReviewFileKey(sessionID: "s", fileID: file.id))
        }
    }
    /// The main thread's part of a frame: SwiftUI's update, layout, drawing what needs
    /// it into the window's layers, and committing them (the GPU composites later).
    /// (Drawing the whole view into a bitmap each step, as a first version did, is a
    /// software render of every row, not a frame.)
    func frame() {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }
    /// Shows the scroll and draws its first frame (ms).
    func open() -> Double {
        let start = Date()
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        frame()
        return Date().timeIntervalSince(start) * 1000
    }
    var scrollView: NSScrollView? {
        var stack: [NSView] = [host]
        while let view = stack.popLast() {
            if let scroll = view as? NSScrollView { return scroll }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }
    /// Scrolls `steps` × `by` points, one frame each (ms per frame).
    func scroll(steps: Int, by: CGFloat) -> [Double] {
        guard let scroll = scrollView else { return [] }
        var times: [Double] = []
        for _ in 0..<steps {
            let start = Date()
            var origin = scroll.contentView.bounds.origin
            origin.y += by
            scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView)
            frame()
            RunLoop.current.run(until: Date().addingTimeInterval(0.001))
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        return times
    }
}

extension ProcessInfo {
    /// The 1-minute load average, so a report says how busy the Mac was.
    var loadAverage: Double { var loads = [Double](repeating: 0, count: 3); return getloadavg(&loads, 3) > 0 ? loads[0] : -1 }
}

private func quantile(_ values: [Double], _ q: Double) -> Double {
    let sorted = values.sorted(); return sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * q))]
}

@main struct MeasureChanges {
    @MainActor static func main() throws {
        let arguments = CommandLine.arguments
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: arguments[1]))) as! [String: Any]
        let changes = ((fixture["session.changes"] as! [String: Any])["values"] as! [String: Any]).values.first as! [String: Any]
        let patches = fixture["_patches"] as? [String: String] ?? [:]
        let spans = fixture["_patch_highlights"] as? [String: String] ?? [:]
        var nine: [ChangedFile] = []
        var ninePatches: [String: (String, String?)] = [:]
        for entry in changes["files"] as! [[String: Any]] {
            let path = entry["path"] as! String, status = entry["status"] as! String
            let added = entry["additions"] as? Int ?? 0, removed = entry["deletions"] as? Int ?? 0
            nine.append(try changed(path, status: status, added: added, removed: removed))
            ninePatches[path] = (patches[path] ?? madeUp(path, added: added, removed: removed), spans[path])
        }
        // 1. The nine-file change: its first frame, then 200 frames of scrolling.
        let small = Harness(files: nine, size: CGSize(width: 620, height: 520))
        try small.publish(ninePatches)
        let paint = small.open()
        // Warm the rows once (the window's first scroll builds the font caches), then measure.
        _ = small.scroll(steps: 20, by: 30)
        small.scrollView?.contentView.scroll(to: .zero)
        let frames = small.scroll(steps: 200, by: 24)
        small.window.close()
        // 2. 300 files, 20,000 changed lines: the first frame.
        var large: [ChangedFile] = []
        var largePatches: [String: (String, String?)] = [:]
        for index in 0..<300 {
            let path = String(format: "src/module%03d/file.swift", index)
            let added = 34 + index % 3, removed = 32 + index % 2
            large.append(try changed(path, status: "M", added: added, removed: removed))
            largePatches[path] = (madeUp(path, added: added, removed: removed), nil)
        }
        let lines = largePatches.values.reduce(0) { $0 + $1.0.split(separator: "\n").filter { $0.hasPrefix("+") || $0.hasPrefix("-") }.count }
        let big = Harness(files: large, size: CGSize(width: 620, height: 520))
        let parseStart = Date()
        try big.publish(largePatches)
        let parse = Date().timeIntervalSince(parseStart) * 1000
        let open = big.open()
        let bigFrames = big.scroll(steps: 100, by: 240)
        big.window.close()
        let report: [String: Any] = [
            "nine_files": ["paint_ms": paint, "scroll_frames": frames.count, "frame_p50_ms": quantile(frames, 0.5),
                           "frame_p95_ms": quantile(frames, 0.95), "frame_max_ms": frames.max() ?? 0,
                           "frames_over_16_7_ms": frames.filter { $0 > 16.7 }.count],
            "large": ["files": large.count, "changed_lines": lines, "parse_ms": parse, "open_ms": open,
                      "scroll_step_pt": 240, "frame_p95_ms": quantile(bigFrames, 0.95), "frame_max_ms": bigFrames.max() ?? 0],
            "bars": ["paint_ms": 150, "frame_p95_ms": 16.7, "open_ms": 500],
            "load_average": ProcessInfo.processInfo.loadAverage,
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: arguments[2]))
        print(String(decoding: data, as: UTF8.self))
        var failures: [String] = []
        if paint > 150 { failures.append("nine files painted in \(Int(paint)) ms (bar 150)") }
        // The 95th percentile: one frame held up by another process on a loaded Mac
        // isn't the view's; the maximum and the count are reported beside it.
        if quantile(frames, 0.95) > 16.7 { failures.append("scroll frames' p95 \(quantile(frames, 0.95)) ms (bar 16.7)") }
        if open > 500 { failures.append("300 files opened in \(Int(open)) ms (bar 500)") }
        if !failures.isEmpty { throw Failure(description: failures.joined(separator: "; ")) }
    }
}
