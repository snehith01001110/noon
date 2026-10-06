import Foundation
import Testing
@testable import AtlasCore

private func coverageFixture() -> [String: Any] {
    ["version": 1, "revision": "r", "file_count": 3, "omitted_file_count": 0,
     "truncated": false, "diagnostic_attribution_incomplete": false,
     "scopes": [["id": "coverage-scope:p:Lg", "path": ".", "configuration_file_ids": ["file:p:Yw"],
                 "configuration_samples_truncated": false, "languages": [
                    ["id": "javascript", "name": "JavaScript", "status": "partial", "supported_scope": "Literal imports",
                     "file_count": 2, "nonregular_count": 0, "verified_reference_count": 1, "diagnostics": []],
                    ["id": "rust", "name": "Rust", "status": "inventory_only", "supported_scope": "No adapter",
                     "file_count": 1, "nonregular_count": 0, "verified_reference_count": 0, "diagnostics": []]
                 ]]]]
}
private func coverageGraph(_ report: [String: Any]?) throws -> ProjectGraphSnapshot {
    var graph: [String: Any] = ["schema_version": 2, "project_id": "p", "revision": "r", "generation": "r",
        "configuration_revision": "0", "index_state": ["state": "ready", "watching": true, "recovered_from_disk": false], "observed_at": 0, "head_commit": "h",
        "coverage": "partial", "supported_scope": "Static subset", "diagnostics": [], "file_count": 3, "areas": [], "edges": []]
    if let report { graph["scope_coverage"] = report }
    return try JSONDecoder().decode(ProjectGraphSnapshot.self, from: JSONSerialization.data(withJSONObject: graph))
}
@Test func coverageSeparatesUnsupportedLanguagesFromInventoryAndLegacyFallback() throws {
    let report = try #require(coverageGraph(coverageFixture()).scopeCoverage)
    #expect(report.summaryLabel == "2 languages · 1 inventory only")
    #expect(report.scopes[0].languages[0].statusLabel == "Static subset")
    #expect(report.scopes[0].languages[1].statusLabel == "Inventory only")
    #expect(try coverageGraph(nil).scopeCoverage == nil)
}
@Test func coverageRejectsMismatchedGenerationVersionAndAccounting() throws {
    for (key, value) in [("version", 2 as Any), ("revision", "older"), ("file_count", 4), ("omitted_file_count", 1)] {
        var report = coverageFixture(); report[key] = value
        #expect(throws: DecodingError.self) { try coverageGraph(report) }
    }
    var report = coverageFixture(); report["scopes"] = []
    #expect(throws: DecodingError.self) { try coverageGraph(report) }
    report["truncated"] = true; report["omitted_file_count"] = 3
    #expect(try coverageGraph(report).scopeCoverage?.omittedFileCount == 3)
}
@Test func coverageRejectsUnboundedAndCrossProjectScopeMetadata() throws {
    let fixture = coverageFixture()
    let original = try #require((fixture["scopes"] as? [[String: Any]])?.first)
    for (key, value) in [("id", "coverage-scope:other:Lg" as Any), ("configuration_file_ids", ["file:other:Yw"]),
                         ("configuration_file_ids", Array(repeating: "file:p:Yw", count: 33)), ("path", String(repeating: "a", count: 65_537))] {
        var scope = original; scope[key] = value
        var report = fixture; report["scopes"] = [scope]
        #expect(throws: DecodingError.self) { try coverageGraph(report) }
    }
    var report = fixture; report["scopes"] = [original, original]
    #expect(throws: DecodingError.self) { try coverageGraph(report) }
    report["scopes"] = (0..<257).map { index in var scope = original; scope["id"] = "coverage-scope:p:\(index)"; return scope }
    #expect(throws: DecodingError.self) { try coverageGraph(report) }
}
@Test func coverageRejectsInvalidLanguageCountsAndPreservesWarnings() throws {
    var fixture = coverageFixture()
    var scopes = try #require(fixture["scopes"] as? [[String: Any]])
    let original = try #require(scopes[0]["languages"] as? [[String: Any]])
    for (key, value) in [("file_count", -1 as Any), ("nonregular_count", 3), ("verified_reference_count", 150_001),
                         ("diagnostics", [["code": "budget", "category": "limit", "count": 0, "message": "Limit reached"]])] {
        var languages = original; languages[0][key] = value
        scopes[0]["languages"] = languages; fixture["scopes"] = scopes
        #expect(throws: DecodingError.self) { try coverageGraph(fixture) }
    }
    var languages = original
    languages[0]["diagnostics"] = [["code": "javascript_commonjs_unresolved", "category": "unsupported", "count": 1, "message": "CommonJS omitted"]]
    scopes[0]["languages"] = languages; fixture["scopes"] = scopes
    let report = try #require(coverageGraph(fixture).scopeCoverage)
    #expect(report.scopes[0].languages[0].diagnostics.first?.code == "javascript_commonjs_unresolved")
    #expect(report.scopes[0].languages[1].diagnostics.isEmpty)
}

@Test func coverageRejectsOversizedTextAndUnknownV1Statuses() throws {
    var fixture = coverageFixture()
    var scopes = try #require(fixture["scopes"] as? [[String: Any]])
    var languages = try #require(scopes[0]["languages"] as? [[String: Any]])
    languages[0]["supported_scope"] = String(repeating: "x", count: 65_536)
    scopes[0]["languages"] = languages; fixture["scopes"] = scopes
    #expect(throws: DecodingError.self) { try coverageGraph(fixture) }
    languages[0]["supported_scope"] = "Literal imports"
    languages[0]["status"] = "complete"
    scopes[0]["languages"] = languages; fixture["scopes"] = scopes
    #expect(throws: DecodingError.self) { try coverageGraph(fixture) }
}

@Test func coverageSummaryDoesNotClaimAnEmptyInventoryWhenDetailsAreOmitted() throws {
    var fixture = coverageFixture()
    fixture["scopes"] = []; fixture["truncated"] = true; fixture["omitted_file_count"] = 3
    let report = try #require(coverageGraph(fixture).scopeCoverage)
    #expect(report.summaryLabel == "Coverage details limited")
}
