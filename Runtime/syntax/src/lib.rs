//! EN1: Atlas's source parsers and import resolvers, apart from the runtime so
//! the map's analysis (`graph`, `graph_coverage`, the architecture adapters)
//! and the code graph's indexer share tested code with no cycle through
//! them: what they need of each other is here (`common`, `paths`).
pub mod common;
pub mod filetypes;
pub mod go_index;
pub mod java_index;
pub mod js_index;
pub mod paths;
pub mod python_index;
pub mod rust_index;
pub mod rust_loose;
pub mod stall;
pub mod swift_index;
pub mod swift_modules;
pub mod symbols;
pub mod toml_io;
pub mod web_resolve;
pub mod web_syntax;
