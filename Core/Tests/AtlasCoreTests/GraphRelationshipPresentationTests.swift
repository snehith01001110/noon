import Foundation
import Testing
@testable import AtlasCore

@Test func relationshipTaxonomyPreservesUnknownKindsAndStaticInputMeaning() throws {
    func edge(_ kind: String) throws -> GraphEdge {
        try JSONDecoder().decode(GraphEdge.self, from: JSONSerialization.data(withJSONObject: ["id":"edge", "source_area_id":"source", "target_area_id":"target", "kind":kind, "evidence_count":1, "evidence_sample":[]]))
    }
    #expect(try edge("type_import").category == .types)
    #expect(try edge("css_import").category == .resources)
    #expect(try edge("module_url_reference").category == .imports)
    #expect(try edge("module_url_reference").typeLabel == "Module URL input")
    #expect(try edge("commonjs_require").category == .imports)
    #expect(try edge("commonjs_require").typeLabel == "CommonJS file input")
    #expect(try edge("go_import").category == .imports)
    #expect(try edge("go_import").typeLabel == "Go package input")
    #expect(try edge("rust_module").category == .imports)
    #expect(try edge("rust_use").typeLabel == "Rust use input")
    #expect(try edge("future_adapter").category == .other)
    #expect(try edge("future_adapter").typeLabel.contains("future_adapter"))
}
@Test func evidenceProvenanceDoesNotPromoteStaticOrUnknownResolutionToCompilerEvidence() throws {
    func record(_ resolver: String) throws -> GraphEvidence {
        try JSONDecoder().decode(GraphEvidence.self, from: JSONSerialization.data(withJSONObject: ["id":"reference", "source_file_id":"source", "target_file_id":"target", "import_specifier":"module", "resolver_kind":resolver]))
    }
    #expect(try record("swift_unique_explicit_type").provenanceLabel == "Swift syntax evidence")
    #expect(try record("swift_indexstoredb_imported").provenanceLabel == "Imported compiler evidence")
    #expect(try record("typescript_paths").provenanceLabel.hasPrefix("Static"))
    #expect(try record("python_static_import").provenanceLabel == "Static Python module import")
    #expect(try record("commonjs_relative_exact").provenanceLabel == "Literal require · exact local file")
    #expect(try record("literal_module_url_input").provenanceLabel.contains("response unverified"))
    #expect(try record("go_local_package_member").provenanceLabel == "Go local package member · build unverified")
    #expect(try record("rust_local_crate_input").provenanceLabel.contains("items unverified"))
    #expect(try record("rust_file_module").provenanceLabel.contains("build unverified"))
    #expect(try record("future_resolver").provenanceLabel == "Unrecognized resolver (future_resolver)")
}
