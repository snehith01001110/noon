import Foundation
import Testing
@testable import AtlasCore

/// PL23: finding crash reports, the `~` rule, the size cap, the words sent.
struct FeedbackTests {
    @Test func crashReportsAreNoonsAndTheBackgroundServicesNewerThanTheLastOpening() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pl23-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let opened = Date().addingTimeInterval(-3600)
        func write(_ name: String, at date: Date) throws {
            let url = folder.appendingPathComponent(name)
            try Data("{}".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        try write("Noon-2026-11-16-101112.ips", at: Date())
        try write("atlas-runtime-2026-11-16-101113.ips", at: Date())
        try write("Noon-2026-11-15-090000.ips", at: opened.addingTimeInterval(-60))  // before the last opening
        try write("Safari-2026-11-16-101114.ips", at: Date())                        // another app's
        try write("Noon-notes.txt", at: Date())                                     // not a report
        let found = CrashReports.find(in: folder, since: opened).map(\.lastPathComponent)
        #expect(found == ["Noon-2026-11-16-101112.ips", "atlas-runtime-2026-11-16-101113.ips"])
        #expect(CrashReports.who(CrashReports.find(in: folder, since: opened)) == "Noon and its background service")
        #expect(CrashReports.find(in: folder.appendingPathComponent("missing"), since: opened).isEmpty)
        // Only Noon's own: a report whose coalition is Terminal (a test run) doesn't count.
        try Data(#"{"app_name":"atlas-runtime"}\n{"coalitionName" : "dev.thenoonlight.atlas"}"#.utf8)
            .write(to: folder.appendingPathComponent("atlas-runtime-2026-11-16-111111.ips"))
        try Data(#"{"app_name":"atlas-runtime"}\n{"coalitionName" : "com.apple.Terminal"}"#.utf8)
            .write(to: folder.appendingPathComponent("atlas-runtime-2026-11-16-111112.ips"))
        #expect(CrashReports.find(in: folder, since: opened, coalition: "dev.thenoonlight.atlas").map(\.lastPathComponent)
            == ["atlas-runtime-2026-11-16-111111.ips"])
    }

    @Test func theHomeFolderIsWrittenTildeOnlyAsAWholePath() {
        let home = "/Users/sam"
        #expect(Feedback.homeWritten("/Users/sam/Projects/app crashed", home: home) == "~/Projects/app crashed")
        #expect(Feedback.homeWritten("cwd \"/Users/sam\" and /Users/sam", home: home) == "cwd \"~\" and ~")
        #expect(Feedback.homeWritten("/Users/samuel/x", home: home) == "/Users/samuel/x")
        #expect(Feedback.homeWritten("nothing here", home: home) == "nothing here")
        #expect(Feedback.homeWritten("/a", home: "/") == "/a")
        // A macOS .ips report escapes every slash.
        let ips = #"{"asi":{"libswiftCore.dylib":["Fatal error: \/Users\/sam\/Projects\/app\/x.swift:12"]},"procPath":"\/Users\/sam\/Apps\/Noon.app"}"#
        let written = Feedback.homeWritten(ips, home: home)
        #expect(!written.contains("sam"), "\(written)")
        #expect(written.contains(#"~\/Projects\/app"#))
    }

    @Test func theSizeCapAndTheWordsSent() {
        #expect(Feedback.fits(1))
        #expect(Feedback.fits(Feedback.maximumBytes))
        #expect(!Feedback.fits(Feedback.maximumBytes + 1))
        #expect(!Feedback.fits(0))
        let message = Feedback.message(what: "The map froze\nafter a merge", replyTo: " me@example.com ", versions: "Noon 0.5.0 (6)")
        #expect(message.subject == "Noon feedback: The map froze")
        #expect(message.body.contains("Reply to: me@example.com"))
        #expect(message.body.hasSuffix("— Noon 0.5.0 (6)"))
        #expect(!Feedback.message(what: "x", replyTo: "", versions: "v").body.contains("Reply to"))
        #expect(FeedbackDestination.current == .email("support@thenoonlight.com"))
        let issue = Feedback.issueURL(versions: "Noon 0.5.0 (6), macOS 27.0.1").absoluteString
        #expect(issue.hasPrefix("https://github.com/snehith01001110/noon-releases/issues/new?body="))
        #expect(issue.contains("macOS%2027.0.1"))
    }
}

/// PL23: the post, against a local server that keeps what it was sent.
struct FeedbackPostTests {
    @Test func thePostReachesALocalServerWithTheWordsAndTheZip() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pl23-post-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let received = folder.appendingPathComponent("received")
        let script = """
        import http.server, sys
        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                data = self.rfile.read(int(self.headers['Content-Length']))
                open(sys.argv[1], 'wb').write(data)
                self.send_response(201); self.end_headers()
            def log_message(self, *a): pass
        s = http.server.HTTPServer(('127.0.0.1', 0), H)
        print(s.server_address[1], flush=True)
        s.handle_request()
        """
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-c", script, received.path]
        let out = Pipe(); server.standardOutput = out
        try server.run()
        defer { server.terminate() }
        let line = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let port = try #require(Int(line))
        let zip = folder.appendingPathComponent("d.zip")
        try Data("PK-zip-bytes".utf8).write(to: zip)
        try await FeedbackPost.send(to: URL(string: "http://127.0.0.1:\(port)/feedback")!,
                                    fields: ["what": "The map froze", "reply_to": "me@example.com"], zip: zip)
        server.waitUntilExit()
        let body = String(decoding: try Data(contentsOf: received), as: UTF8.self)
        #expect(body.contains("The map froze") && body.contains("me@example.com") && body.contains("PK-zip-bytes"))
        #expect(body.contains("filename=\"diagnostics.zip\""))
    }

    @Test func onlyHTTPSAndNothingOverTheCap() async throws {
        await #expect(throws: FeedbackPost.Failure.notHTTPS) {
            try await FeedbackPost.send(to: URL(string: "http://example.com/feedback")!, fields: [:], zip: nil)
        }
        let big = FileManager.default.temporaryDirectory.appendingPathComponent("pl23-big-\(UUID().uuidString).zip")
        try Data(count: Feedback.maximumBytes + 1).write(to: big)
        defer { try? FileManager.default.removeItem(at: big) }
        await #expect(throws: FeedbackPost.Failure.tooLarge) {
            try await FeedbackPost.send(to: URL(string: "https://127.0.0.1/feedback")!, fields: [:], zip: big)
        }
    }
}
