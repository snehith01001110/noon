import Foundation

/// Display taxonomy only. Unknown wire kinds remain available rather than being inferred.
public enum GraphRelationshipCategory: String, CaseIterable, Sendable {
    case imports, types, resources, other
    public var title: String {
        switch self { case .imports: "Imports"; case .types: "Type references"; case .resources: "Resources"; case .other: "Other" }
    }
    public var symbol: String {
        switch self { case .imports: "arrow.right"; case .types: "t.square"; case .resources: "doc.richtext"; case .other: "questionmark.circle" }
    }
    public static func category(for kind: String) -> Self {
        switch kind {
        case "import", "js_import", "go_import", "rust_module", "rust_use", "commonjs_require", "module_url_reference": .imports
        case "type_import", "swift_type_reference", "swift_compiler_reference": .types
        case "html_script", "html_stylesheet", "html_asset", "css_import", "css_asset", "resource_input": .resources
        default: .other
        }
    }
}
public extension GraphEdge {
    var category: GraphRelationshipCategory { .category(for: kind) }
    var typeLabel: String {
        switch kind {
        case "import", "js_import": "Module import"
        case "commonjs_require": "CommonJS file input"
        case "go_import": "Go package input"
        case "rust_module": "Rust module input"
        case "rust_use": "Rust use input"
        case "type_import": "Type import"
        case "swift_type_reference": "Swift type reference"
        case "swift_compiler_reference": "Imported compiler reference"
        case "html_script": "HTML script"
        case "html_stylesheet": "HTML stylesheet"
        case "html_asset": "HTML resource"
        case "css_import": "CSS import"
        case "css_asset": "CSS resource"
        case "resource_input": "Resource input"
        case "module_url_reference": "Module URL input"
        default: "Other relationship (\(kind))"
        }
    }
}
public extension GraphEvidence {
    var provenanceLabel: String {
        switch resolverKind {
        case "swift_unique_explicit_type": "Swift syntax evidence"
        case "swift_indexstoredb_imported": "Imported compiler evidence"
        case "relative_explicit": "Literal import · exact local file"
        case "commonjs_relative_exact": "Literal require · exact local file"
        case "python_static_import": "Static Python module import"
        case "rust_file_module": "Declared Rust file module · build unverified"
        case "rust_qualified_module_input": "Qualified Rust module input · items unverified"
        case "rust_local_crate_input": "Declared local Rust crate input · items unverified"
        case "go_local_package_member": "Go local package member · build unverified"
        case "typescript_source_resolution": "Static TypeScript source resolution"
        case "typescript_paths": "Static TypeScript path alias"
        case "typescript_base_url": "Static TypeScript base URL"
        case "workspace_package_literal": "Declared local package entry"
        case "package_imports_literal": "Local package import mapping"
        case "web_resource_exact": "Literal local resource"
        case "literal_resource_input": "Literal resource input · plugin output unverified"
        case "literal_module_url_input": "Local module URL input · response unverified"
        default: "Unrecognized resolver (\(resolverKind))"
        }
    }
}
