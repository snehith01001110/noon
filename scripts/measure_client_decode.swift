import AtlasCore
import Darwin
import Foundation

// SP0 (the SP2 bar): how long a 6 MB reply's decode holds back a small reply behind
// it. Before SP2 every reply was decoded on the runtime client's one serial queue
// (`RuntimeClient.received`); since SP2 that queue only frames, and replies decode
// concurrently. A stand-in
// runtime (`measure_client_decode.sh` writes it) answers a whole-map-sized request
// with a ~6 MB frame and, right after it, a ~100-byte frame; the small reply carries
// the moment it was written (CLOCK_UPTIME_RAW, shared by both processes). Its delay
// is from that moment until its request's caller has it. Five rounds after one
// warm-up, the small reply alone first for the floor.
//
// Prints a JSON report. Exit 1 past the bar (5 ms) only with `--enforce` (on in
// verify.sh since SP2).
//
// Usage: measure-client-decode <stand-in runtime> [--enforce]

private func uptimeNanoseconds() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

private func percentile(_ values: [Double], _ q: Double) -> Double {
    let sorted = values.sorted()
    return sorted.isEmpty ? .nan : sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))]
}

private func smallReply(_ client: RuntimeClient, round: Int) async throws -> Double {
    let reply = try await client.request("session.output", params: .object(["id": .string("small-\(round)"), "after": .number(0)]), timeout: 60)
    let delivered = uptimeNanoseconds()
    guard case .number(let written) = reply["written_ns"] else { throw RuntimeFailure("The stand-in's small reply has no written_ns") }
    return (Double(delivered) - written) / 1_000_000
}

/// Numbers as JSON prints them exactly (2 decimals), not as binary doubles.
private func printable(_ value: Any) -> Any {
    switch value {
    case let number as Double: NSDecimalNumber(string: String(format: "%.2f", number))
    case let dictionary as [String: Any]: dictionary.mapValues(printable)
    case let array as [Any]: array.map(printable)
    default: value
    }
}

@main
struct MeasureClientDecode {
    static func main() async throws {
        let arguments = CommandLine.arguments.dropFirst()
        guard let runtime = arguments.first else {
            FileHandle.standardError.write(Data("usage: measure-client-decode <stand-in runtime> [--enforce]\n".utf8)); exit(2)
        }
        let enforce = arguments.contains("--enforce") || ProcessInfo.processInfo.environment["ATLAS_ENFORCE_SPEED_BARS"] == "1"
        let data = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-sp0-decode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: data) }
        let client = try RuntimeClient(executable: URL(fileURLWithPath: runtime), dataDirectory: data)

        var alone: [Double] = []
        for round in 0..<6 { let value = try await smallReply(client, round: 1000 + round); if round > 0 { alone.append(value) } }

        var behind: [Double] = []
        var bigBytes = 0
        for round in 0..<6 {
            let big = Task { try await client.request("architecture.whole.files", params: .object(["round": .number(Double(round))]), timeout: 60) }
            // The big request is on the wire first; the stand-in answers both together.
            try await Task.sleep(for: .milliseconds(30))
            let delay = try await smallReply(client, round: round)
            let page = try await big.value
            if case .array(let files) = page["files"] { bigBytes = files.count }
            if round > 0 { behind.append(delay) }
        }
        let report = PerformanceLog.shared.report(PerformanceReportContext(configuration: "harness", appVersion: "-", build: "-",
                                                                            projects: 0, tasks: 0, runningTasks: 0))
        let bigDecode = report.decode_ms["architecture"]
        let p50 = percentile(behind, 0.5), worst = behind.max() ?? .nan
        let bar = 5.0
        let result: [String: Any] = [
            "bar": "A 6 MB map page's decode delays a terminal reply by ≤ \(bar) ms (SP2)",
            "big_reply_files": bigBytes,
            "big_decode_ms": ["p50": bigDecode?.p50 ?? -1, "max": bigDecode?.max ?? -1],
            "small_alone_ms": ["p50": percentile(alone, 0.5), "max": alone.max() ?? -1],
            "small_behind_big_ms": ["p50": p50, "max": worst, "rounds": behind],
            "pass": worst <= bar, "enforced": enforce,
        ]
        let json = try JSONSerialization.data(withJSONObject: printable(result), options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: json, as: UTF8.self))
        let line = String(format: "client decode: a small reply behind a 6 MB one waits p50 %.1f ms, max %.1f ms (bar ≤ %.0f ms): %@\n",
                          p50, worst, bar, worst <= bar ? "pass" : enforce ? "FAIL" : "over the bar (not enforced)")
        FileHandle.standardError.write(Data(line.utf8))
        exit(enforce && !(worst <= bar) ? 1 : 0)
    }
}
