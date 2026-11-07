//! EN3b: what a file is by its name's extension, in one table: its language,
//! whether the map counts it as code, draws connections between its files, and
//! whether Noon indexes it (the code graph, the map's source counts, symbols).
//!
//! Sets that differ on purpose keep their own lists, each saying so: folder
//! grouping (`graph_config::is_grouping_source`), the Dockerfile adapter's
//! text files, the web adapters' module resolution order, Supabase's
//! scripts, the editor's highlighting.

/// A file name's extension: the bytes after its last `.`, if the name has
/// one (`Makefile` has none; `.gitignore`'s is `gitignore`, as every table
/// before this one read it).
pub fn extension(path: &[u8]) -> Option<&[u8]> {
    let name = path.rsplit(|b| *b == b'/').next().unwrap_or(path);
    name.rsplit(|b| *b == b'.')
        .next()
        .filter(|e| e.len() < name.len())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum FileType {
    JavaScript,
    TypeScript,
    /// TypeScript with JSX (its own grammar).
    Tsx,
    Python,
    /// `.pyi`: Python declarations only.
    PythonStub,
    Swift,
    Go,
    Rust,
    Java,
    Kotlin,
    /// `.kts`: Kotlin scripts (Gradle's build files), counted as Kotlin but
    /// not indexed (N8: they declare builds, not the project's code).
    KotlinScript,
    CSharp,
    /// `.c`. A `.h` header may be C, C++ or Objective-C (a Swift framework's
    /// umbrella header too), so headers follow their sources and have none.
    C,
    Cpp,
    ObjectiveC,
    Ruby,
    Php,
    Dart,
    Elixir,
    Scala,
    Haskell,
    Lua,
    Zig,
}

impl FileType {
    /// A path's type by its extension, if it is code Noon names.
    pub fn of(path: &[u8]) -> Option<FileType> {
        Some(match extension(path)? {
            b"js" | b"mjs" | b"cjs" | b"jsx" => FileType::JavaScript,
            b"ts" | b"mts" | b"cts" => FileType::TypeScript,
            b"tsx" => FileType::Tsx,
            b"py" => FileType::Python,
            b"pyi" => FileType::PythonStub,
            b"swift" => FileType::Swift,
            b"go" => FileType::Go,
            b"rs" => FileType::Rust,
            b"java" => FileType::Java,
            b"kt" => FileType::Kotlin,
            b"kts" => FileType::KotlinScript,
            b"cs" => FileType::CSharp,
            b"c" => FileType::C,
            b"cc" | b"cpp" | b"cxx" | b"hh" | b"hpp" | b"hxx" => FileType::Cpp,
            b"m" | b"mm" => FileType::ObjectiveC,
            b"rb" => FileType::Ruby,
            b"php" => FileType::Php,
            b"dart" => FileType::Dart,
            b"ex" | b"exs" => FileType::Elixir,
            b"scala" => FileType::Scala,
            b"hs" => FileType::Haskell,
            b"lua" => FileType::Lua,
            b"zig" => FileType::Zig,
            _ => return None,
        })
    }

    /// The language's name, as the map says it.
    pub fn language(self) -> &'static str {
        match self {
            FileType::JavaScript => "JavaScript",
            FileType::TypeScript | FileType::Tsx => "TypeScript",
            FileType::Python | FileType::PythonStub => "Python",
            FileType::Swift => "Swift",
            FileType::Go => "Go",
            FileType::Rust => "Rust",
            FileType::Java => "Java",
            FileType::Kotlin | FileType::KotlinScript => "Kotlin",
            FileType::CSharp => "C#",
            FileType::C => "C",
            FileType::Cpp => "C++",
            FileType::ObjectiveC => "Objective-C",
            FileType::Ruby => "Ruby",
            FileType::Php => "PHP",
            FileType::Dart => "Dart",
            FileType::Elixir => "Elixir",
            FileType::Scala => "Scala",
            FileType::Haskell => "Haskell",
            FileType::Lua => "Lua",
            FileType::Zig => "Zig",
        }
    }

    /// Code the map counts in its language note (P0.4); stubs aren't.
    pub fn counted(self) -> bool {
        self != FileType::PythonStub
    }

    /// Whether the map draws connections between its files: imports for
    /// JavaScript, TypeScript and Python, type references for Swift.
    pub fn connected(self) -> bool {
        matches!(
            self,
            FileType::JavaScript
                | FileType::TypeScript
                | FileType::Tsx
                | FileType::Python
                | FileType::Swift
        )
    }

    /// Whether Noon indexes its files: the code graph's languages, a source
    /// file for the map's counts.
    pub fn indexed(self) -> bool {
        matches!(
            self,
            FileType::JavaScript
                | FileType::TypeScript
                | FileType::Tsx
                | FileType::Python
                | FileType::Swift
                | FileType::Go
                | FileType::Rust
                | FileType::Java
                | FileType::Kotlin
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn extensions_name_their_types_and_only_names_with_more_have_one() {
        assert_eq!(extension(b"src/a.tsx"), Some(&b"tsx"[..]));
        assert_eq!(extension(b".gitignore"), Some(&b"gitignore"[..]));
        assert_eq!(extension(b"dir.d/Makefile"), None);
        assert_eq!(FileType::of(b"a.mjs"), Some(FileType::JavaScript));
        assert_eq!(FileType::of(b"a.pyi"), Some(FileType::PythonStub));
        assert_eq!(FileType::of(b"a.h"), None);
        assert_eq!(FileType::of(b"go"), None, "a name, not an extension");
        assert!(FileType::Tsx.indexed() && FileType::Tsx.connected());
        assert!(FileType::Go.indexed() && !FileType::Go.connected());
        assert!(!FileType::PythonStub.indexed() && !FileType::PythonStub.counted());
        assert!(FileType::Java.indexed() && !FileType::Java.connected());
        assert!(FileType::Kotlin.indexed() && !FileType::Kotlin.connected());
    }

    /// EN3b review: the whole table, as the map's language note says it.
    #[test]
    fn every_extension_names_its_language() {
        let table = [
            ("js mjs cjs jsx", "JavaScript", true, true),
            ("ts mts cts tsx", "TypeScript", true, true),
            ("py", "Python", true, true),
            ("swift", "Swift", true, true),
            ("go", "Go", false, true),
            ("rs", "Rust", false, true),
            ("java", "Java", false, true),
            ("kt", "Kotlin", false, true),
            ("cs", "C#", false, false),
            ("c", "C", false, false),
            ("cc cpp cxx hh hpp hxx", "C++", false, false),
            ("m mm", "Objective-C", false, false),
            ("rb", "Ruby", false, false),
            ("php", "PHP", false, false),
            ("dart", "Dart", false, false),
            ("ex exs", "Elixir", false, false),
            ("scala", "Scala", false, false),
            ("hs", "Haskell", false, false),
            ("lua", "Lua", false, false),
            ("zig", "Zig", false, false),
        ];
        for (extensions, language, connected, indexed) in table {
            for extension in extensions.split(' ') {
                let t = FileType::of(format!("a.{extension}").as_bytes()).unwrap();
                assert_eq!(
                    (t.language(), t.connected(), t.indexed(), t.counted()),
                    (language, connected, indexed, true),
                    "{extension}"
                );
            }
        }
        let script = FileType::of(b"build.gradle.kts").unwrap();
        assert_eq!(
            (
                script.language(),
                script.connected(),
                script.indexed(),
                script.counted()
            ),
            ("Kotlin", false, false, true)
        );
        let stub = FileType::of(b"a.pyi").unwrap();
        assert_eq!(
            (
                stub.language(),
                stub.connected(),
                stub.indexed(),
                stub.counted()
            ),
            ("Python", false, false, false)
        );
    }
}
