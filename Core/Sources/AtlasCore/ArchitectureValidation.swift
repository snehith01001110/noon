import Foundation

// Canonical form, derived identifiers, hashes and stages 5–9 of `architecture_map_v1`.
// A line-for-line port of Runtime/src/architecture/{canonical,validate}.rs: keep the
// visiting order identical, because it decides which code a document reports.

enum ArchitectureCanonical {
    private struct Fields {
        var items: [(String, ArchitectureCanon)] = []
        mutating func text(_ key: String, _ value: String) { items.append((key, .text(value))) }
        mutating func optional(_ key: String, _ value: String?) { if let value { items.append((key, .text(value))) } }
        mutating func integer(_ key: String, _ value: UInt64) { items.append((key, .integer(value))) }
        mutating func texts(_ key: String, _ values: [String]) { items.append((key, .array(values.map { .text($0) }))) }
        mutating func value(_ key: String, _ value: ArchitectureCanon) { items.append((key, value)) }
        var done: ArchitectureCanon { .object(items) }
    }

    static func versioned(_ v: ArchitectureVersioned) -> ArchitectureCanon { .object([("id", .text(v.id)), ("version", .integer(v.version))]) }

    static func proof(_ steps: [ArchitectureProofStep]) -> ArchitectureCanon {
        .array(steps.map { step in
            var f = Fields()
            f.text("evidence_id", step.evidenceID)
            f.optional("claim", step.claim)
            return f.done
        })
    }

    static func entity(_ e: ArchitectureEntity, full: Bool) -> ArchitectureCanon {
        var f = Fields()
        f.text("id", e.id)
        f.text("kind", e.kind.rawValue)
        f.text("name", e.name)
        f.text("adapter", e.adapter)
        f.texts("owned_paths", e.ownedPaths)
        if full {
            f.value("proof", proof(e.proof))
            f.integer("evidence_count", e.evidenceCount)
        }
        f.optional("context_id", e.contextID)
        f.optional("detail", e.detail)
        f.optional("reference", e.reference)
        if let t = e.technology {
            let basis: ArchitectureCanon = .object([("kind", .text(t.basisKind.rawValue)), ("key", .text(t.basisKey))])
            f.value("technology", .object([("id", .text(t.id)), ("label", .text(t.label)), ("basis", basis)]))
        }
        f.optional("unresolved", e.unresolved)
        f.optional("legacy_area_key", e.legacyAreaKey)
        if let n = e.fileCount { f.integer("file_count", n) }
        if let n = e.sourceFileCount { f.integer("source_file_count", n) }
        return f.done
    }

    static func condition(_ c: ArchitectureCondition) -> ArchitectureCanon {
        var f = Fields()
        f.text("kind", c.kind.rawValue)
        f.text("subject", c.subject)
        f.optional("value", c.value)
        f.value("negated", .bool(c.negated))
        return f.done
    }

    static func conditions(_ cs: [ArchitectureCondition]) -> ArchitectureCanon { .array(cs.map(condition)) }

    static func relation(_ r: ArchitectureRelation, full: Bool) -> ArchitectureCanon {
        var f = Fields()
        f.text("id", r.id)
        f.text("family", r.family.rawValue)
        f.text("source", r.source)
        f.text("target", r.target)
        f.text("adapter", r.adapter)
        if full {
            f.value("proof", proof(r.proof))
            f.integer("evidence_count", r.evidenceCount)
        }
        f.optional("context_id", r.contextID)
        f.optional("label", r.label)
        f.optional("protocol", r.protocol)
        f.value("conditions", conditions(r.conditions))
        return f.done
    }

    static func evidence(_ e: ArchitectureEvidence) -> ArchitectureCanon {
        .object([
            ("id", .text(e.id)), ("path", .text(e.path)), ("digest", .text(e.digest)), ("start", .integer(e.start)),
            ("end", .integer(e.end)), ("line_start", .integer(e.lineStart)), ("line_end", .integer(e.lineEnd)),
        ])
    }

    static func context(_ c: ArchitectureContext) -> ArchitectureCanon {
        var f = Fields()
        f.text("id", c.id)
        f.text("kind", c.kind.rawValue)
        f.text("name", c.name)
        f.text("adapter", c.adapter)
        f.texts("inputs", c.inputs)
        f.value("is_default", .bool(c.isDefault))
        f.texts("profiles", c.profiles)
        f.optional("parent_id", c.parentID)
        f.optional("instantiated_by", c.instantiatedBy)
        return f.done
    }

    static func note(_ n: ArchitectureNote, full: Bool) -> ArchitectureCanon {
        var f = Fields()
        f.text("code", n.code)
        f.text("message", n.message)
        f.optional("path", n.path)
        f.optional("subject_id", n.subjectID)
        if full { f.texts("evidence_ids", n.evidenceIDs) }
        return f.done
    }

    static func coverage(_ c: ArchitectureCoverage, full: Bool) -> ArchitectureCanon {
        .object([
            ("id", .text(c.id)), ("entity_id", .text(c.entityID)), ("adapter", .text(c.adapter)), ("status", .text(c.status.rawValue)),
            ("declarations", .integer(c.declarations)), ("relations", .integer(c.relations)),
            ("notes", .array(c.notes.map { note($0, full: full) })), ("omitted_notes", .integer(c.omittedNotes)),
        ])
    }

    static func occurrence(_ o: ArchitectureOccurrence) -> ArchitectureCanon {
        var f = Fields()
        f.text("id", o.id)
        f.text("entity_id", o.entityID)
        f.text("context_id", o.contextID)
        f.optional("parent_entity_id", o.parentEntityID)
        return f.done
    }

    private static func records(_ p: ArchitecturePublication, full: Bool) -> [(String, ArchitectureCanon)] {
        [
            ("entities", .array(p.entities.map { entity($0, full: full) })),
            ("relations", .array(p.relations.map { relation($0, full: full) })),
            ("contexts", .array(p.contexts.map(context))),
            ("coverage", .array(p.coverage.map { coverage($0, full: full) })),
            ("occurrences", .array(p.occurrences.map(occurrence))),
        ]
    }

    private static func identityFields(_ p: ArchitecturePublication) -> [(String, ArchitectureCanon)] {
        [
            ("schema", .text(p.schema)), ("schema_version", .integer(p.schemaVersion)), ("tier", .text(p.tier.rawValue)),
            ("profile", versioned(p.profile)), ("semantic_revision", .text(p.semanticRevision)),
            ("adapters", .array(p.adapters.map(versioned))), ("evidence", .array(p.evidence.map(evidence))),
        ] + records(p, full: true)
    }

    static func publication(_ p: ArchitecturePublication) -> ArchitectureCanon {
        if let tree = p.extended { return Self.tree(tree, .whole, p) }
        return .object([
            ("project_id", .text(p.projectID)), ("generation", .integer(p.generation)),
            ("input_fingerprint", .text(p.inputFingerprint)), ("publication_id", .text(p.publicationID)),
        ] + identityFields(p))
    }

    static func semanticRevision(_ p: ArchitecturePublication) -> String {
        if let tree = p.extended { return ArchitectureBytes.sha256Label(Self.tree(tree, .semantic, p).bytes) }
        let fields: [(String, ArchitectureCanon)] = [
            ("schema", .text("atlas.architecture-semantic")), ("schema_version", .integer(ArchitecturePublication.schemaVersion)),
        ] + records(p, full: false)
        return ArchitectureBytes.sha256Label(ArchitectureCanon.object(fields).bytes)
    }

    static func publicationID(_ p: ArchitecturePublication) -> String {
        if let tree = p.extended { return ArchitectureBytes.sha256Label(Self.tree(tree, .identity, p).bytes) }
        return ArchitectureBytes.sha256Label(ArchitectureCanon.object(identityFields(p)).bytes)
    }

    /// EN2: any part of a version 2 tree as it is (a record whose size is checked).
    static func raw(_ value: ArchitectureJSON) -> ArchitectureCanon {
        switch value {
        case .object(let map): return .object(map.map { (String(decoding: $0.key, as: UTF8.self), raw($0.value)) })
        case .array(let items): return .array(items.map(raw))
        case .string(let text): return .text(text)
        case .integer(let value): return .integer(value)
        case .bool(let value): return .bool(value)
        }
    }

    /// EN2: which of a version 2 tree's fields a form covers (Rust's `Form`).
    enum TreeForm { case whole, identity, semantic }
    private static let envelope: Set<String> = ["project_id", "generation", "input_fingerprint", "publication_id"]
    private static let notSemantic: Set<String> = ["semantic_revision", "tier", "profile", "adapters", "evidence"]

    /// A version 2 document's tree as a canonical value in `form`: the whole
    /// (its envelope as `p` has it), what `publication_id` covers (all but the
    /// envelope), or what `semantic_revision` covers (the records and any
    /// field this reader doesn't know, without proof, evidence counts and
    /// note evidence, under the semantic schema's name).
    static func tree(_ value: ArchitectureJSON, _ form: TreeForm, _ p: ArchitecturePublication, _ path: [String] = []) -> ArchitectureCanon {
        switch value {
        case .object(let map):
            let top = path.isEmpty
            var fields: [(String, ArchitectureCanon)] = []
            for (raw, child) in map {
                let key = String(decoding: raw, as: UTF8.self)
                switch form {
                case .whole: break
                case .identity: if top && envelope.contains(key) { continue }
                case .semantic:
                    if top && (envelope.contains(key) || notSemantic.contains(key)) { continue }
                    if (path == ["entities", "*"] || path == ["relations", "*"]) && (key == "proof" || key == "evidence_count") { continue }
                    if path == ["coverage", "*", "notes", "*"] && key == "evidence_ids" { continue }
                }
                if top {
                    switch (form, key) {
                    case (.semantic, "schema"): fields.append((key, .text("atlas.architecture-semantic"))); continue
                    case (.whole, "project_id"): fields.append((key, .text(p.projectID))); continue
                    case (.whole, "generation"): fields.append((key, .integer(p.generation))); continue
                    case (.whole, "input_fingerprint"): fields.append((key, .text(p.inputFingerprint))); continue
                    case (.whole, "publication_id"): fields.append((key, .text(p.publicationID))); continue
                    default: break
                    }
                }
                fields.append((key, tree(child, form, p, path + [key])))
            }
            return .object(fields)
        case .array(let items): return .array(items.map { tree($0, form, p, path + ["*"]) })
        case .string(let text): return .text(text)
        case .integer(let value): return .integer(value)
        case .bool(let value): return .bool(value)
        }
    }

    private static func utf8(_ value: String?) -> [UInt8]? { value.map { Array($0.utf8) } }

    static func relationID(_ r: ArchitectureRelation) -> String {
        "relation:" + ArchitectureBytes.derived("atlas.relation.v1", [
            utf8(r.adapter), utf8(r.family.rawValue), utf8(r.source), utf8(r.target), utf8(r.contextID), utf8(r.label),
            utf8(r.protocol), conditions(r.conditions).bytes,
        ])
    }

    static func evidenceID(_ e: ArchitectureEvidence) -> String {
        "evidence:" + ArchitectureBytes.derived("atlas.evidence.v1", [utf8(e.path), utf8(e.digest), utf8(String(e.start)), utf8(String(e.end))])
    }

    static func coverageID(_ c: ArchitectureCoverage) -> String {
        "coverage:" + ArchitectureBytes.derived("atlas.coverage.v1", [utf8(c.adapter), utf8(c.entityID)])
    }

    static func occurrenceID(_ o: ArchitectureOccurrence) -> String {
        "occurrence:" + ArchitectureBytes.derived("atlas.occurrence.v1", [utf8(o.entityID), utf8(o.contextID)])
    }
}

enum ArchitectureValidator {
    typealias T = ArchitectureText

    static func validate(_ p: ArchitecturePublication) throws {
        try grammar(p)
        try arrays(p)
        try structure(p)
        try derivedIDs(p)
        try hashes(p)
    }

    static func invalid(_ message: String) -> ArchitectureError { ArchitectureError(.invalidValue, message) }

    // MARK: Stage 5

    static func adapterField(_ adapter: String, _ at: String) throws {
        if !T.isAdapterID(adapter) || T.reservedAdapters.contains(adapter) {
            throw ArchitectureError(.invalidIdentifier, "\(at) adapter \(T.clip(adapter)) is not an adapter ID")
        }
    }

    static func optionalText(_ value: String?, max: Int, _ field: String) throws {
        if let value { try T.checkText(value, min: 1, max: max, field) }
    }

    static func proofGrammar(_ proof: [ArchitectureProofStep], _ evidenceCount: UInt64, _ at: String) throws {
        for step in proof {
            try T.checkDerivedID(step.evidenceID, kind: "evidence", "\(at) proof")
            try optionalText(step.claim, max: 256, "\(at) claim")
        }
        if evidenceCount < UInt64(proof.count) { throw invalid("\(at) evidence_count is below its proof length") }
    }

    static func recordSize(_ record: ArchitectureCanon, _ at: String) throws {
        if record.bytes.count > ArchitectureLimits.recordBytes { throw ArchitectureError(.tooLarge, "\(at) is larger than 256 KiB") }
    }

    static func grammar(_ p: ArchitecturePublication) throws {
        if !T.isUUID(p.projectID) { throw ArchitectureError(.invalidIdentifier, "project_id is not a lowercase UUID") }
        if !T.isAdapterID(p.profile.id) { throw ArchitectureError(.invalidIdentifier, "profile id is not an adapter-style ID") }
        if !(1...65_535).contains(p.profile.version) { throw invalid("profile version is out of range") }
        for (field, value) in [("input_fingerprint", p.inputFingerprint), ("semantic_revision", p.semanticRevision), ("publication_id", p.publicationID)]
        where !T.isDigest(value) {
            throw invalid("\(field) is not a sha256 digest")
        }
        for adapter in p.adapters {
            try adapterField(adapter.id, "adapters")
            if !(1...65_535).contains(adapter.version) { throw invalid("adapter \(adapter.id) version is out of range") }
        }
        if !p.adapters.contains(where: { ArchitectureBytes.equal($0.id, "atlas") }) { throw invalid("adapters must include atlas") }
        for e in p.entities { try entityGrammar(e) }
        for r in p.relations { try relationGrammar(r) }
        for e in p.evidence { try evidenceGrammar(e) }
        for c in p.contexts { try contextGrammar(c) }
        for c in p.coverage { try coverageGrammar(c) }
        for o in p.occurrences {
            try T.checkDerivedID(o.id, kind: "occurrence", "occurrence id")
            try T.checkRecordID(o.entityID, adapter: nil, "occurrence entity_id")
            try T.checkRecordID(o.contextID, adapter: nil, "occurrence context_id")
            if let parent = o.parentEntityID { try T.checkRecordID(parent, adapter: nil, "occurrence parent_entity_id") }
            try recordSize(ArchitectureCanonical.occurrence(o), "occurrence")
        }
    }

    static func entityGrammar(_ e: ArchitectureEntity) throws {
        try adapterField(e.adapter, "entity")
        try T.checkRecordID(e.id, adapter: e.adapter, "entity id")
        let at = "entity \(T.clip(e.id))"
        try T.checkText(e.name, min: 1, max: 256, "\(at) name")
        // The root is owned by the repository and by packages declared at the root.
        // EN2: rules about specific kinds leave a newer schema's alone.
        for path in e.ownedPaths {
            _ = try T.decodePath(path, allowRoot: [.repository, .application, .library].contains(e.kind) || !e.kind.isKnown)
        }
        try proofGrammar(e.proof, e.evidenceCount, at)
        if let context = e.contextID { try T.checkRecordID(context, adapter: nil, "\(at) context_id") }
        try optionalText(e.detail, max: 256, "\(at) detail")
        try optionalText(e.reference, max: 256, "\(at) reference")
        if let t = e.technology {
            if !T.isTechnologyID(t.id) { throw ArchitectureError(.invalidIdentifier, "\(at) technology id is invalid") }
            try T.checkText(t.label, min: 1, max: 64, "\(at) technology label")
            try T.checkText(t.basisKey, min: 1, max: 256, "\(at) technology basis key")
        }
        if let code = e.unresolved {
            if !T.isNoteCode(code) { throw invalid("\(at) unresolved is not a code") }
            if ![.interface, .externalEndpoint, .ingress, .setting, .buildStep].contains(e.kind) && e.kind.isKnown {
                throw invalid("\(at) kind \(e.kind.rawValue) cannot be unresolved")
            }
        }
        if let key = e.legacyAreaKey, e.kind != .sourceGroup || !T.isLegacyAreaKey(key) {
            throw ArchitectureError(.legacyArea, "\(at) has an invalid legacy_area_key")
        }
        switch (e.fileCount, e.sourceFileCount) {
        case (nil, nil): break
        case let (files?, source?) where (e.kind == .sourceGroup || !e.kind.isKnown) && source <= files: break
        default: throw invalid("\(at) file counts need a source_group, both counts and source_file_count at most file_count")
        }
        try recordSize(ArchitectureCanonical.entity(e, full: true), at)
    }

    static func relationGrammar(_ r: ArchitectureRelation) throws {
        try T.checkDerivedID(r.id, kind: "relation", "relation id")
        let at = "relation \(T.clip(r.id))"
        try T.checkRecordID(r.source, adapter: nil, "\(at) source")
        try T.checkRecordID(r.target, adapter: nil, "\(at) target")
        try adapterField(r.adapter, at)
        try proofGrammar(r.proof, r.evidenceCount, at)
        if r.family == .contains, r.contextID != nil || !r.conditions.isEmpty { throw invalid("\(at): contains takes no context or conditions") }
        if let context = r.contextID { try T.checkRecordID(context, adapter: nil, "\(at) context_id") }
        try optionalText(r.label, max: 256, "\(at) label")
        if let value = r.protocol, !T.isProtocol(value) { throw invalid("\(at) protocol is invalid") }
        for c in r.conditions { try conditionGrammar(c, at) }
        try recordSize(ArchitectureCanonical.relation(r, full: true), at)
    }

    static func conditionGrammar(_ c: ArchitectureCondition, _ at: String) throws {
        let at = "\(at) condition \(c.kind.rawValue)"
        if c.kind.isKnown && (c.kind == .environmentEquals) != (c.value != nil) {
            throw invalid("\(at): value is required exactly for environment_equals")
        }
        switch c.kind {
        case .environmentEquals:
            if !T.isEnvironmentName(c.subject) { throw invalid("\(at) subject is not an environment variable name") }
        case .profileActive:
            if !T.isProfileName(c.subject) { throw invalid("\(at) subject is not a profile name") }
        case .buildScope:
            if !["dev", "build", "test"].contains(where: { ArchitectureBytes.equal($0, c.subject) }) {
                throw invalid("\(at) subject is not a build scope")
            }
        case .featureEnabled:
            try T.checkText(c.subject, min: 1, max: 256, at)
            let parts = Array(c.subject.utf8).split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            if parts.count != 2 || parts.contains(where: \.isEmpty) { throw invalid("\(at) subject is not package/feature") }
        default:
            // `target_matches`, `expression`, and a newer schema's (EN2).
            try T.checkText(c.subject, min: 1, max: 256, at)
        }
        if let value = c.value {
            try T.checkText(value, min: 0, max: 256, "\(at) value")
            if T.isSensitiveKey(c.subject.utf8) { throw ArchitectureError(.unredactedCredential, "\(at) compares a credential variable") }
        }
    }

    static func evidenceGrammar(_ e: ArchitectureEvidence) throws {
        try T.checkDerivedID(e.id, kind: "evidence", "evidence id")  // user-text: internal
        _ = try T.decodePath(e.path, allowRoot: false)
        if !T.isDigest(e.digest) { throw invalid("evidence digest is not a sha256 digest") }  // user-text: internal
        let pathOnly = e.start == 0 && e.end == 0 && e.lineStart == 1 && e.lineEnd == 1
        if !(e.start < e.end || pathOnly) { throw invalid("evidence \(T.clip(e.id)) has an empty or reversed range") }  // user-text: internal
        if e.lineStart == 0 || e.lineStart > e.lineEnd { throw invalid("evidence \(T.clip(e.id)) has invalid lines") }  // user-text: internal
        try recordSize(ArchitectureCanonical.evidence(e), "evidence")
    }

    static func contextGrammar(_ c: ArchitectureContext) throws {
        try adapterField(c.adapter, "context")
        try T.checkRecordID(c.id, adapter: c.adapter, "context id")
        let at = "context \(T.clip(c.id))"
        try T.checkText(c.name, min: 1, max: 256, "\(at) name")
        for input in c.inputs { _ = try T.decodePath(input, allowRoot: false) }
        if let profile = c.profiles.first(where: { !T.isProfileName($0) }) { throw invalid("\(at) profile \(T.clip(profile)) is invalid") }
        if c.isDefault, !c.profiles.isEmpty { throw invalid("\(at): a default context has no profiles") }
        if let parent = c.parentID { try T.checkRecordID(parent, adapter: nil, "\(at) parent_id") }
        if let entity = c.instantiatedBy { try T.checkRecordID(entity, adapter: nil, "\(at) instantiated_by") }
        try recordSize(ArchitectureCanonical.context(c), at)
    }

    static func coverageGrammar(_ c: ArchitectureCoverage) throws {
        try T.checkDerivedID(c.id, kind: "coverage", "coverage id")
        try T.checkRecordID(c.entityID, adapter: nil, "coverage entity_id")
        try adapterField(c.adapter, "coverage")
        for n in c.notes {
            if !T.isNoteCode(n.code) { throw invalid("note code \(T.clip(n.code)) is invalid") }
            try T.checkText(n.message, min: 1, max: 512, "note message")
            if let path = n.path { _ = try T.decodePath(path, allowRoot: false) }
            if let subject = n.subjectID, (try? T.checkRecordID(subject, adapter: nil, "note subject_id")) == nil {
                try T.checkDerivedID(subject, kind: "relation", "note subject_id")
            }
            for id in n.evidenceIDs { try T.checkDerivedID(id, kind: "evidence", "note evidence_ids") }
        }
        if c.omittedNotes > 0, c.notes.count < ArchitectureLimits.notes {
            throw invalid("omitted_notes is set although fewer than 64 notes are present")
        }
        try recordSize(ArchitectureCanonical.coverage(c, full: true), "coverage")
    }

    // MARK: Stage 6

    static func recordOrder(_ ids: [String], _ what: String) throws {
        for (previous, id) in zip(ids, ids.dropFirst()) {
            if ArchitectureBytes.equal(previous, id) { throw ArchitectureError(.duplicateIdentifier, "\(what) \(T.clip(id)) appears twice") }
            if !ArchitectureBytes.less(previous, id) { throw ArchitectureError(.notCanonical, "\(what) are not sorted by id") }
        }
    }

    static func strictlyIncreasing(_ items: [[UInt8]], _ what: String) throws {
        for (previous, item) in zip(items, items.dropFirst()) where !ArchitectureBytes.less(previous, item) {
            throw ArchitectureError(.notCanonical, "\(what) are not sorted and unique")
        }
    }

    static func uniqueProof(_ proof: [ArchitectureProofStep], _ at: String) throws {
        var seen = Set<[UInt8]>()
        if proof.contains(where: { !seen.insert(Array($0.evidenceID.utf8)).inserted }) {
            throw ArchitectureError(.notCanonical, "\(at) proof repeats evidence")  // user-text: internal
        }
    }

    /// `(code, message, path, subject_id)` with an absent field first.
    static func noteLess(_ a: ArchitectureNote, _ b: ArchitectureNote) -> Bool {
        func key(_ n: ArchitectureNote) -> [[UInt8]?] { [Array(n.code.utf8), Array(n.message.utf8), n.path.map { Array($0.utf8) }, n.subjectID.map { Array($0.utf8) }] }
        for (x, y) in zip(key(a), key(b)) {
            switch (x, y) {
            case (nil, nil): continue
            case (nil, _?): return true
            case (_?, nil): return false
            case let (x?, y?):
                if x == y { continue }
                return ArchitectureBytes.less(x, y)
            }
        }
        return false
    }

    static func arrays(_ p: ArchitecturePublication) throws {
        for (a, b) in zip(p.adapters, p.adapters.dropFirst()) {
            if ArchitectureBytes.equal(a.id, b.id) { throw ArchitectureError(.mixedVersions, "adapter \(a.id) is listed twice") }
            if !ArchitectureBytes.less(a.id, b.id) { throw ArchitectureError(.notCanonical, "adapters are not sorted by id") }
        }
        try recordOrder(p.entities.map(\.id), "entities")
        for e in p.entities {
            try strictlyIncreasing(try e.ownedPaths.map { try T.decodePath($0, allowRoot: true) }, "owned_paths")
            try uniqueProof(e.proof, "entity")
        }
        try recordOrder(p.relations.map(\.id), "relations")
        for r in p.relations {
            try uniqueProof(r.proof, "relation")
            try strictlyIncreasing(r.conditions.map { ArchitectureCanonical.condition($0).bytes }, "conditions")
        }
        try recordOrder(p.evidence.map(\.id), "evidence")
        try recordOrder(p.contexts.map(\.id), "contexts")
        for c in p.contexts {
            var seen = Set<[UInt8]>()
            if c.inputs.contains(where: { !seen.insert(Array($0.utf8)).inserted }) {
                throw ArchitectureError(.notCanonical, "context inputs repeat a path")
            }
            try strictlyIncreasing(c.profiles.map { Array($0.utf8) }, "profiles")
        }
        try recordOrder(p.coverage.map(\.id), "coverage")
        for c in p.coverage {
            for (a, b) in zip(c.notes, c.notes.dropFirst()) where !noteLess(a, b) {
                throw ArchitectureError(.notCanonical, "notes are not sorted and unique")
            }
            for n in c.notes { try strictlyIncreasing(n.evidenceIDs.map { Array($0.utf8) }, "note evidence_ids") }
        }
        try recordOrder(p.occurrences.map(\.id), "occurrences")
    }

    // MARK: Stage 7

    /// Every identifier here passed the ASCII grammars of stage 5, so `String` keys
    /// compare as bytes.
    struct Index {
        let entities: [String: ArchitectureEntity]
        let relations: Set<String>
        let evidence: Set<String>
        let contexts: Set<String>
        let adapters: Set<String>

        init(_ p: ArchitecturePublication) {
            entities = Dictionary(p.entities.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            relations = Set(p.relations.map(\.id))
            evidence = Set(p.evidence.map(\.id))
            contexts = Set(p.contexts.map(\.id))
            adapters = Set(p.adapters.map(\.id))
        }

        func check(_ found: Bool, _ what: String, _ id: String) throws {
            if !found { throw ArchitectureError(.danglingReference, "unknown \(what) \(T.clip(id))") }
        }
        func adapter(_ id: String) throws { try check(adapters.contains(id), "adapter", id) }
        func entity(_ id: String) throws { try check(entities[id] != nil, "entity", id) }
        func context(_ id: String) throws { try check(contexts.contains(id), "context", id) }
        func proof(_ steps: [ArchitectureProofStep]) throws {
            for step in steps { try check(evidence.contains(step.evidenceID), "evidence", step.evidenceID) }
        }
        func home(_ entity: String) -> String? { entities[entity]?.contextID }
    }

    static func structure(_ p: ArchitecturePublication) throws {
        let index = Index(p)
        try references(p, index)

        let repositories = p.entities.filter { $0.kind == .repository }
        if repositories.count != 1 || repositories[0].ownedPaths != [""] {
            throw ArchitectureError(.repositoryEntity, "a publication has exactly one repository entity, owning the root")
        }
        for e in p.entities where e.proof.isEmpty && e.kind != .repository && e.kind != .sourceGroup {
            throw ArchitectureError(.missingEvidence, "entity \(T.clip(e.id)) has no proof")
        }
        for r in p.relations where r.proof.isEmpty && r.family != .contains {
            throw ArchitectureError(.missingEvidence, "relation \(T.clip(r.id)) has no proof")
        }
        for r in p.relations where [.routes, .configuredEndpoint, .startsAfter].contains(r.family) && r.contextID == nil {
            throw ArchitectureError(.missingContext, "\(r.family.rawValue) relation \(T.clip(r.id)) has no context")
        }
        try contextRules(p, index)
        try containment(p, index)
        for r in p.relations { try incompatible(r.conditions, r.id) }
        if p.tier == .structure,
           let r = p.relations.first(where: {
               $0.family.isKnown && ![.contains, .builds, .packages, .imports, .references, .startsAfter].contains($0.family)
           }) {
            throw ArchitectureError(.tierViolation, "a structure publication cannot contain \(r.family.rawValue) relations")
        }
        var defaults = Set<String>()
        for c in p.contexts where c.isDefault {
            if !defaults.insert("\(c.kind.rawValue)\u{0}\(c.parentID ?? "")\u{0}\(c.parentID == nil ? 0 : 1)").inserted {
                throw invalid("more than one default \(c.kind.rawValue) context")
            }
        }
    }

    static func references(_ p: ArchitecturePublication, _ index: Index) throws {
        for e in p.entities {
            try index.adapter(e.adapter)
            try index.proof(e.proof)
            if let context = e.contextID { try index.context(context) }
        }
        for r in p.relations {
            try index.entity(r.source)
            try index.entity(r.target)
            try index.adapter(r.adapter)
            try index.proof(r.proof)
            if let context = r.contextID { try index.context(context) }
        }
        for c in p.contexts {
            try index.adapter(c.adapter)
            if let parent = c.parentID { try index.context(parent) }
            if let entity = c.instantiatedBy { try index.entity(entity) }
        }
        for c in p.coverage {
            try index.entity(c.entityID)
            try index.adapter(c.adapter)
            for n in c.notes {
                if let subject = n.subjectID { try index.check(index.entities[subject] != nil || index.relations.contains(subject), "subject", subject) }
                for id in n.evidenceIDs { try index.check(index.evidence.contains(id), "evidence", id) }
            }
        }
        for o in p.occurrences {
            try index.entity(o.entityID)
            try index.context(o.contextID)
            if let parent = o.parentEntityID { try index.entity(parent) }
        }
    }

    static func contextRules(_ p: ArchitecturePublication, _ index: Index) throws {
        for r in p.relations {
            let contexts = Set([index.home(r.source), index.home(r.target), r.contextID].compactMap { $0 })
            if contexts.count > 1 { throw ArchitectureError(.contextMismatch, "relation \(T.clip(r.id)) joins different contexts") }
        }
        let placed = Set(p.occurrences.map { "\($0.entityID) \($0.contextID)" })
        for o in p.occurrences {
            if let home = index.home(o.entityID), home != o.contextID {
                throw ArchitectureError(.contextMismatch, "entity \(T.clip(o.entityID)) occurs outside its home context")
            }
            if let parent = o.parentEntityID, !placed.contains("\(parent) \(o.contextID)") {
                throw ArchitectureError(.contextMismatch, "occurrence parent \(T.clip(parent)) is not in the same context")
            }
        }
    }

    /// Walks `parents` from every key in byte order; a revisit within one walk is a cycle.
    static func acyclic(_ parents: [String: String], _ what: String) throws {
        var done = Set<String>()
        for start in parents.keys.sorted(by: ArchitectureBytes.less) {
            var walk = Set<String>()
            var node = start
            while !done.contains(node) {
                if !walk.insert(node).inserted { throw ArchitectureError(.containmentCycle, "\(what) form a cycle at \(T.clip(node))") }
                guard let parent = parents[node] else { break }
                node = parent
            }
            done.formUnion(walk)
        }
    }

    static func containment(_ p: ArchitecturePublication, _ index: Index) throws {
        var container: [String: String] = [:]
        for r in p.relations where r.family == .contains {
            if r.source == r.target { throw ArchitectureError(.containmentCycle, "entity \(T.clip(r.source)) contains itself") }
            if container[r.target] != nil { throw ArchitectureError(.multipleContainers, "entity \(T.clip(r.target)) has more than one container") }
            container[r.target] = r.source
        }
        // Each container's paths are decoded once; coverage is a prefix lookup, so the
        // check stays linear in the total number of owned paths.
        var decoded: [String: Prefixes] = [:]
        for memberID in container.keys.sorted(by: ArchitectureBytes.less) {
            guard let member = index.entities[memberID], let ownerID = container[memberID], let owner = index.entities[ownerID] else { continue }
            let allowed: Bool
            if member.kind == .repository {
                allowed = false
            } else if owner.kind == .repository {
                allowed = member.kind == .sourceGroup
            } else if member.kind == .sourceGroup {
                let owned = decoded[owner.id] ?? Prefixes(owner.ownedPaths.map { (try? T.decodePath($0, allowRoot: true)) ?? [] })
                decoded[owner.id] = owned
                allowed = member.ownedPaths.allSatisfy { owned.covers((try? T.decodePath($0, allowRoot: false)) ?? []) }
            } else {
                allowed = true
            }
            if !allowed {
                throw ArchitectureError(.ownershipContainment, "\(owner.kind.rawValue) \(T.clip(owner.id)) cannot contain \(member.kind.rawValue) \(T.clip(member.id))")
            }
        }
        try acyclic(container, "contains relations")
        var byContext: [String: [String: String]] = [:]
        for o in p.occurrences { if let parent = o.parentEntityID { byContext[o.contextID, default: [:]][o.entityID] = parent } }
        for contextID in byContext.keys.sorted(by: ArchitectureBytes.less) { try acyclic(byContext[contextID] ?? [:], "occurrence parents") }
        var contextParents: [String: String] = [:]
        for c in p.contexts { if let parent = c.parentID { contextParents[c.id] = parent } }
        try acyclic(contextParents, "context parents")
    }

    /// Whether some path in `owned` (raw bytes; empty is the root) owns `file`.
    /// Owned paths keyed by length and prefix hash, so a coverage query is one pass
    /// over the file (mirrors Rust `Prefixes`).
    struct Prefixes {
        struct Key: Hashable {
            let length: Int
            let hash: UInt64
        }

        var root = false
        var paths: [Key: [[UInt8]]] = [:]

        static func step(_ hash: UInt64, _ byte: UInt8) -> UInt64 { hash &* 0x0000_0100_0000_01b3 &+ (UInt64(byte) + 1) }

        init(_ owned: [[UInt8]]) {
            for path in owned {
                if path.isEmpty {
                    root = true
                    continue
                }
                paths[Key(length: path.count, hash: path.reduce(0, Prefixes.step)), default: []].append(path)
            }
        }

        /// The root, `file` itself, or a prefix of `file` ending before a `/`.
        func covers(_ file: [UInt8]) -> Bool {
            if root { return true }
            func found(_ length: Int, _ hash: UInt64) -> Bool {
                paths[Key(length: length, hash: hash)]?.contains { $0.elementsEqual(file[..<length]) } ?? false
            }
            var hash: UInt64 = 0
            for (i, byte) in file.enumerated() {
                if byte == UInt8(ascii: "/"), found(i, hash) { return true }
                hash = Prefixes.step(hash, byte)
            }
            return found(file.count, hash)
        }
    }

    static func incompatible(_ conditions: [ArchitectureCondition], _ relation: String) throws {
        for (i, a) in conditions.enumerated() {
            for b in conditions[(i + 1)...] {
                let sameSubject = ArchitectureBytes.equal(a.subject, b.subject)
                let negation = a.kind == b.kind && sameSubject && ArchitectureBytes.equal(a.value, b.value) && a.negated != b.negated
                let conflict = a.kind == .environmentEquals && b.kind == .environmentEquals && !a.negated && !b.negated && sameSubject
                    && !ArchitectureBytes.equal(a.value, b.value)
                if negation || conflict {
                    throw ArchitectureError(.incompatibleConditions, "relation \(T.clip(relation)) has contradictory conditions")
                }
            }
        }
    }

    // MARK: Stages 8–9

    static func derivedIDs(_ p: ArchitecturePublication) throws {
        func mismatch(_ what: String, _ id: String) -> ArchitectureError {
            ArchitectureError(.derivedIDMismatch, "\(what) \(T.clip(id)) does not match its fields")
        }
        for r in p.relations where ArchitectureCanonical.relationID(r) != r.id { throw mismatch("relation", r.id) }
        for e in p.evidence where ArchitectureCanonical.evidenceID(e) != e.id { throw mismatch("evidence", e.id) }
        for c in p.coverage where ArchitectureCanonical.coverageID(c) != c.id { throw mismatch("coverage", c.id) }
        for o in p.occurrences where ArchitectureCanonical.occurrenceID(o) != o.id { throw mismatch("occurrence", o.id) }
    }

    static func hashes(_ p: ArchitecturePublication) throws {
        if ArchitectureCanonical.semanticRevision(p) != p.semanticRevision {
            throw ArchitectureError(.hashMismatch, "semantic_revision does not match the records")
        }
        if ArchitectureCanonical.publicationID(p) != p.publicationID {
            throw ArchitectureError(.hashMismatch, "publication_id does not match the publication")
        }
    }
}
