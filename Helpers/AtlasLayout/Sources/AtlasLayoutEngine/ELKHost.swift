import CryptoKit
import Foundation
import JavaScriptCore

/// Hosts the pinned elkjs bundle in a JavaScriptCore context. The context gets only the
/// shims ELK needs: `global` (not `self`, which would select the web-worker path), a bounded `console` writing to stderr, and
/// `setTimeout`/`clearTimeout` backed by a FIFO queue that `layout` pumps. There is no
/// file, network or module API. Not thread-safe: use from one thread at a time.
public final class ELKHost {
    public struct HostError: Error, CustomStringConvertible {
        public let code: String
        public let description: String
        init(_ code: String, _ description: String) { self.code = code; self.description = description }
    }

    /// Checks the bundle bytes against the compiled-in SHA-256 before anything evaluates them.
    public static func verifiedSource(at url: URL, expectedSHA256: String) throws -> String {
        let data = try Data(contentsOf: url)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == expectedSHA256 else {
            throw HostError("bundle-mismatch", "ELK bundle \(url.lastPathComponent) has SHA-256 \(digest); expected \(expectedSHA256)")
        }
        guard let source = String(data: data, encoding: .utf8) else { throw HostError("bundle-mismatch", "ELK bundle is not UTF-8") }
        return source
    }

    private let context: JSContext
    private var timers: [(id: Int, callback: JSValue)] = []
    private var nextTimer = 1
    private var thrown: String?
    private var consoleBytes = 0
    private static let consoleLimit = 8_192
    private static let timerLimit = 1_000_000

    public init(source: String) throws {
        guard let context = JSContext() else { throw HostError("host", "JavaScriptCore context unavailable") }
        self.context = context
        context.name = "atlas-layout"
        context.exceptionHandler = { [weak self] _, exception in
            self?.thrown = exception?.toString() ?? "JavaScript exception"
        }
        let setTimeout: @convention(block) (JSValue) -> Int = { [weak self] callback in
            guard let self else { return 0 }
            guard callback.isObject, self.timers.count < Self.timerLimit else {
                self.thrown = self.thrown ?? "setTimeout without a function or too many timers"
                return 0
            }
            let id = self.nextTimer
            self.nextTimer += 1
            self.timers.append((id, callback))
            return id
        }
        let clearTimeout: @convention(block) (JSValue) -> Void = { [weak self] id in
            guard let self, id.isNumber else { return }
            let target = Int(id.toInt32())
            self.timers.removeAll { $0.id == target }
        }
        let log: @convention(block) () -> Void = { [weak self] in
            guard let self, self.consoleBytes < Self.consoleLimit else { return }
            // Bounded in bytes, and each argument is clipped before joining.
            let remaining = Self.consoleLimit - self.consoleBytes
            let text = (JSContext.currentArguments() as? [JSValue] ?? []).map { ($0.toString() ?? "").utf8.prefix(remaining) }
                .map { String(decoding: $0, as: UTF8.self) }.joined(separator: " ")
            var line = Data(text.utf8.prefix(remaining - 1))
            line.append(10)
            self.consoleBytes += line.count
            FileHandle.standardError.write(line)
        }
        context.evaluateScript("var global = globalThis; var console = {};")
        context.setObject(setTimeout, forKeyedSubscript: "setTimeout" as NSString)
        context.setObject(clearTimeout, forKeyedSubscript: "clearTimeout" as NSString)
        let console = context.objectForKeyedSubscript("console")!
        for name in ["log", "info", "debug", "warn", "error", "err"] { console.setObject(log, forKeyedSubscript: name as NSString) }
        context.evaluateScript(source)
        if let thrown { throw HostError("bundle-error", "ELK bundle failed to load: \(thrown)") }
        guard context.objectForKeyedSubscript("ELK")?.isObject == true else { throw HostError("bundle-error", "ELK bundle did not define ELK") }
        context.evaluateScript("""
            var __atlasState = null;
            function __atlasLayout(text) {
              __atlasState = { done: false };
              new ELK().layout(JSON.parse(text)).then(
                function (result) { __atlasState = { done: true, result: JSON.stringify(result) }; },
                function (error) { __atlasState = { done: true, error: __atlasDescribe(error) }; });
            }
            // GWT exceptions carry their Java class and message; minified stacks alone are unreadable.
            function __atlasDescribe(error) {
              if (!error) { return "ELK failed without an error"; }
              var name = (error.constructor && error.constructor.name) || error.name || "Error";
              var message = error.message || (error.toString && error.toString()) || String(error);
              if (error.__java$exception && error.__java$exception.toString) { message = String(error.__java$exception.toString()); }
              return ("ELK internal error: " + name + ": " + message).slice(0, 500);
            }
            function __atlasHang() { for (;;) {} }
            """)
        if let thrown { throw HostError("host", "layout shim failed: \(thrown)") }
    }

    /// Runs one ELK layout, pumping queued timers until the promise settles. Throws for
    /// any JavaScript exception, a stalled promise or a passed deadline (checked between
    /// callbacks; the helper's native watchdog covers a callback that never returns).
    public func layout(_ graph: Data, deadline: Date) throws -> Data {
        timers.removeAll()
        thrown = nil
        consoleBytes = 0
        guard let text = String(data: graph, encoding: .utf8) else { throw HostError("layout-error", "graph is not UTF-8") }
        context.objectForKeyedSubscript("__atlasLayout").call(withArguments: [text])
        while true {
            if let thrown { throw HostError("javascript-exception", thrown) }
            if let state = context.objectForKeyedSubscript("__atlasState"), state.forProperty("done")?.toBool() == true {
                if let error = state.forProperty("error"), !error.isUndefined { throw HostError("layout-error", error.toString() ?? "ELK failed") }
                guard let result = state.forProperty("result")?.toString() else { throw HostError("layout-error", "ELK returned no result") }
                return Data(result.utf8)
            }
            guard Date() < deadline else { throw HostError("deadline", "layout passed its deadline") }
            guard !timers.isEmpty else { throw HostError("layout-error", "ELK stalled with no pending work") }
            let next = timers.removeFirst()
            next.callback.call(withArguments: [])
        }
    }

    /// Evaluates a script and returns its string value (tests inspect the sandbox with this).
    func evaluateForTesting(_ script: String) -> String? {
        thrown = nil
        let value = context.evaluateScript(script)
        return thrown == nil ? value?.toString() : nil
    }

    /// Test hook: an uninterruptible JavaScript loop.
    public func hang() { context.objectForKeyedSubscript("__atlasHang").call(withArguments: []) }
}
