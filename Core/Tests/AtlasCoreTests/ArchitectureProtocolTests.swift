import Foundation
import Testing
@testable import AtlasCore

private let vectorDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Runtime/fixtures/architecture/vectors")

private func vector(_ name: String) throws -> Data { try Data(contentsOf: vectorDirectory.appendingPathComponent(name)) }

private func code(_ data: Data) -> String {
    do {
        _ = try ArchitecturePublication.decode(data)
        return "valid"
    } catch let error as ArchitectureError {
        return error.code.rawValue
    } catch {
        return "unexpected \(error)"
    }
}

private func replacing(_ data: Data, _ old: String, _ new: String) throws -> Data {
    let text = String(decoding: data, as: UTF8.self)
    let range = try #require(text.range(of: old))
    return Data(text.replacingCharacters(in: range, with: new).utf8)
}

@Test func sharedArchitectureVectorsProduceTheirExpectedCodes() throws {
    let manifest = try #require(JSONSerialization.jsonObject(with: vector("manifest.json")) as? [String: Any])
    let items = try #require(manifest["vectors"] as? [[String: String]])
    #expect(items.count >= 80)
    var failures: [String] = []
    for item in items {
        let file = try #require(item["file"]), expected = try #require(item["expect"])
        let data = try vector(file)
        let actual = code(data)
        if actual != expected { failures.append("\(file): expected \(expected), got \(actual)") }
        if expected == "valid", let publication = try? ArchitecturePublication.decode(data), publication.canonicalJSON() != data {
            failures.append("\(file): re-encoding differs")
        }
    }
    #expect(failures.isEmpty, "\(failures.joined(separator: "\n"))")
}

/// EN2: a version 2 document keeps what this reader doesn't know: its
/// unknown fields count in its hashes, its unknown values are kept as written.
@Test func aVersion2DocumentKeepsWhatThisReaderDoesNotKnow() throws {
    let data = try vector("valid-v2-extended.json")
    let publication = try ArchitecturePublication.decode(data)
    #expect(publication.canonicalJSON() == data)
    let workflow = try #require(publication.entities.first { $0.kind.rawValue == "workflow" })
    #expect(!workflow.kind.isKnown && workflow.kind != .component)
    #expect(publication.relations.contains { $0.family.rawValue == "awaits_health" && !$0.family.isKnown })
    #expect(publication.contexts.contains { $0.kind.rawValue == "nomad" })
    #expect(ArchitectureProjection.kindLabel(workflow.kind) == "Workflow")
    // A version 1 document's tree gives its typed hashes.
    let base = try vector("valid-base.json")
    var typed = try ArchitecturePublication.decode(base)
    let expected = (typed.publicationID, typed.semanticRevision)
    typed.extended = try ArchitectureJSON.parse(base)
    #expect((ArchitectureCanonical.publicationID(typed), ArchitectureCanonical.semanticRevision(typed)) == expected)
    #expect(typed.canonicalJSON() == base)
}

@Test func architectureDecodingIgnoresWhitespaceAndKeyOrder() throws {
    let data = try vector("valid-base.json")
    let object = try JSONSerialization.jsonObject(with: data)
    let pretty = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .withoutEscapingSlashes])
    #expect(try ArchitecturePublication.decode(pretty).canonicalJSON() == data)
}

@Test func architectureDecoderRejectsWhatFoundationWouldAccept() throws {
    let base = try vector("valid-base.json")
    #expect(code(try replacing(base, #""profile":{"id":"default","version":1}"#, #""profile":["default",1]"#)) == "invalid_value")
    #expect(code(try replacing(base, #""generation":7"#, #""generation":7.0"#)) == "invalid_value")
    #expect(code(Data([0xEF, 0xBB, 0xBF]) + base) == "malformed_json")
    #expect(code(try replacing(base, #""generation":7"#, #""generation":7,"generation":8"#)) == "duplicate_field")
    #expect(code(try replacing(base, #""generation":7"#, #""generation":true"#)) == "invalid_value")
    // NFC and NFD spellings of one key are different keys, so the second is unknown.
    #expect(code(try replacing(base, #""generation":7"#, "\"generation\":7,\"caf\u{e9}\":1,\"cafe\u{301}\":1")) == "unknown_field")
    #expect(code(try replacing(base, #""generation":7"#, #""generation":7,"x":"\u+041""#)) == "malformed_json")
}

@Test func architectureLexicalLimitsMatchTheRuntime() {
    func check(_ text: String) -> String { code(Data(text.utf8)) }
    #expect(check(String(repeating: "[", count: 16) + String(repeating: "]", count: 16)) == "invalid_value")
    #expect(check(String(repeating: "[", count: 17) + String(repeating: "]", count: 17)) == "malformed_json")
    #expect(check(#"{"a":9007199254740992}"#) == "invalid_value")
    #expect(check(#"{"a":"\ud800"}"#) == "malformed_json")
    #expect(check(#"{"a":null}"#) == "invalid_value")
    #expect(check("{} x") == "malformed_json")
    #expect(check(#"{"schema_version":1}"#) == "missing_field")
}

@Test func architectureOwnershipPrefersLongestPathThenDeclaredKinds() throws {
    let publication = try ArchitecturePublication.decode(vector("valid-base.json"))
    func owner(_ path: String) -> String? { publication.owner(of: Array(path.utf8))?.name }
    #expect(owner("README.md") == "full-stack-fastapi-template")
    #expect(owner("backend/pyproject.toml") == "backend")
    #expect(publication.owner(of: Array("backend/app/models.py".utf8))?.kind == .application)
    #expect(owner("backend/app/main.py") == "app.main:app")
}

@Test func architectureBase64AndRedactionMatchTheRuntimeRules() throws {
    for raw: [UInt8] in [[], [0x41], [0x61, 0x2F, 0xFF, 0xFE], Array("backend/app".utf8)] {
        let encoded = ArchitectureBytes.base64URL(raw)
        #expect(ArchitectureBytes.decodeBase64URL(encoded) == raw)
    }
    for bad in ["QR", "QQ==", "Q", "a+b", "a/b"] { #expect(ArchitectureBytes.decodeBase64URL(bad) == nil) }
    for ok in ["DATABASE_URL", "postgresql://db:5432/app", "Host(`${DOMAIN:-localhost}`)", "token: ${GITHUB_TOKEN}",
               "POSTGRES_PASSWORD: <redacted>", "https://h/?token=&page=2", "email user@example.com",
               "password: ${POSTGRES_PASSWORD:?Variable not set}", "password: ${P:-<redacted>}", "password: ${A:-${B}}",
               #""password": "<redacted>""#] {
        #expect((try? ArchitectureText.checkRedaction(Array(ok.utf8), "t")) != nil, "\(ok)")
    }
    for bad in ["postgresql://postgres:${POSTGRES_PASSWORD:?Variable not set}@db:5432/app", "https://ghp_token@github.com/x",
                "https://api.example/v1?Access_Token=abc", "https://x.example/cb#id_token=abc", "https://x.example/?api%5Fkey=1",
                "SECRET_KEY=changethis", #"{"password": "hunter2"}"#, #""client_secret":"abc123""#,
                "'api_key': 'sk-live-abc123'", "PASSWORD=${X}hunter2", "password: ${UNCLOSED",
                "SECRET_KEY: ${SECRET_KEY:-changethis}", "password: ${A:-${B:-hunter2}}", "password: ${#PASSWORD}"] {
        #expect((try? ArchitectureText.checkRedaction(Array(bad.utf8), "t")) == nil, "\(bad)")
    }
}

/// Differential run against the runtime: `ATLAS_ARCH_DIFF_DIR=<dir>` writes
/// `<dir>/swift-codes.txt` with one `file code` line per `*.json` document.
@Test func architectureDifferentialCodesWhenRequested() throws {
    guard let path = ProcessInfo.processInfo.environment["ATLAS_ARCH_DIFF_DIR"] else { return }
    let directory = URL(fileURLWithPath: path)
    let files = try FileManager.default.contentsOfDirectory(atPath: path).filter { $0.hasSuffix(".json") }.sorted()
    var out = ""
    for file in files { out += "\(file) \(code(try Data(contentsOf: directory.appendingPathComponent(file))))\n" }
    try Data(out.utf8).write(to: directory.appendingPathComponent("swift-codes.txt"))
}

@Test func architectureContainmentCoverageIsLinear() throws {
    func entity(_ id: String, _ kind: ArchitectureEntityKind, _ paths: [String]) -> ArchitectureEntity {
        ArchitectureEntity(id: id, kind: kind, name: "x", adapter: "structure", ownedPaths: paths, proof: [], evidenceCount: 0,
                           contextID: nil, detail: nil, reference: nil, technology: nil, unresolved: nil, legacyAreaKey: nil)
    }
    var ownerPaths = (0..<255).map { ArchitectureBytes.base64URL(Array("long/\($0)/\(String(repeating: "z", count: 600))".utf8)) }
    ownerPaths.append(ArchitectureBytes.base64URL(Array("b".utf8)))
    var entities = [entity("structure:owner", .component, ownerPaths)]
    var relations: [ArchitectureRelation] = []
    for g in 0..<100 {
        entities.append(entity("structure:g\(g)", .sourceGroup, (0..<256).map { ArchitectureBytes.base64URL(Array("b/\(g)/\($0)".utf8)) }))
        relations.append(ArchitectureRelation(id: "relation:\(g)", family: .contains, source: "structure:owner", target: "structure:g\(g)",
                                              adapter: "structure", proof: [], evidenceCount: 0, contextID: nil, label: nil, protocol: nil, conditions: []))
    }
    let publication = ArchitecturePublication(
        schema: ArchitecturePublication.schema, schemaVersion: 1, projectID: "", generation: 0, tier: .structure,
        profile: ArchitectureVersioned(id: "default", version: 1), inputFingerprint: "", semanticRevision: "", publicationID: "",
        adapters: [], entities: entities, relations: relations, evidence: [], contexts: [], coverage: [], occurrences: [])
    let started = Date()
    try ArchitectureValidator.containment(publication, ArchitectureValidator.Index(publication))
    // Deep paths: about 2,000 components each, matched by one hash pass.
    let deep = ArchitectureValidator.Prefixes([Array("b".utf8)])
    let file = Array(("b" + String(repeating: "/x", count: 2_000)).utf8)
    for _ in 0..<200 { #expect(deep.covers(file)) }
    #expect(!deep.covers(Array("bb/x".utf8)) && ArchitectureValidator.Prefixes([[]]).covers(Array("z".utf8)))
    #expect(Date().timeIntervalSince(started) < 10)
}
