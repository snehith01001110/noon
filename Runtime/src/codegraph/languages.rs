//! The analyzers the code graph drives one file at a time (`Resolving`):
//! Python, Go, Rust, Swift and Java (N7 moved them out of `extract`).

use super::extract::{Language, Resolving, DEADLINE, FILE_TIME, PROJECT};
use anyhow::Result;
use std::collections::BTreeMap;
use std::time::Instant;

impl Resolving for crate::python_index::Analyzer {
    const LANGUAGE: Language = Language::Python;
    type Parsed = crate::python_index::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS3: the permissive rules (`likely` edges), the code graph's only.
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::python_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        self.finish_collecting(PROJECT, files, membership)
    }
    fn counts(kind: &str) -> bool {
        kind == "import"
    }
}

/// N7: Java's imports, same-package references and wildcard imports.
impl Resolving for crate::java_index::Analyzer {
    const LANGUAGE: Language = Language::Java;
    type Parsed = crate::java_index::Parsed;
    fn start(deadline: Instant) -> Self {
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::java_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "java_import"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
    fn parse_context(path: &[u8], content: &[u8]) -> Option<Self::Parsed> {
        crate::java_index::parse_any(path, content, Instant::now() + DEADLINE, FILE_TIME)
            .map(Self::context)
    }
}

impl Resolving for crate::go_index::Analyzer {
    const LANGUAGE: Language = Language::Go;
    type Parsed = crate::go_index::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS5: the permissive rules (`likely` edges), the code graph's only.
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::go_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "go_import"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
    fn parse_context(path: &[u8], content: &[u8]) -> Option<Self::Parsed> {
        crate::go_index::parse_any(path, content, Instant::now() + DEADLINE, FILE_TIME)
            .map(Self::context)
    }
}

impl Resolving for crate::rust_loose::Analyzer {
    const LANGUAGE: Language = Language::Rust;
    type Parsed = crate::rust_loose::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS2: the strict analyzer (exact) and the loose one (likely).
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::rust_loose::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "rust_module" || kind == "rust_use"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
    fn parse_context(path: &[u8], content: &[u8]) -> Option<Self::Parsed> {
        crate::rust_loose::parse_both(path, content, Instant::now() + DEADLINE, FILE_TIME)
            .map(Self::context)
    }
}

impl Resolving for crate::swift_index::Analyzer {
    const LANGUAGE: Language = Language::Swift;
    type Parsed = crate::swift_index::Parsed;
    fn start(deadline: Instant) -> Self {
        // MS1: the permissive rules (`likely` edges), the code graph's only.
        Self::for_codegraph(deadline, FILE_TIME)
    }
    fn observe(
        &mut self,
        path: &[u8],
        kind: &str,
        source: Option<&[u8]>,
        retained: Option<Self::Parsed>,
        length: Option<usize>,
    ) -> Result<Option<Self::Parsed>> {
        crate::swift_index::Analyzer::observe(self, path, kind, source, retained, length)
    }
    fn resolve(
        self,
        files: &BTreeMap<Vec<u8>, &'static str>,
        membership: &BTreeMap<Vec<u8>, String>,
    ) -> (crate::js_index::Analysis, Vec<crate::js_index::Unresolved>) {
        (self.finish(PROJECT, files, membership), Vec::new())
    }
    fn counts(kind: &str) -> bool {
        kind == "swift_type_reference"
    }
    fn context(parsed: Self::Parsed) -> Self::Parsed {
        parsed.context()
    }
}
