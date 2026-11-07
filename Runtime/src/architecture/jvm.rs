//! N7b: Gradle and Maven modules as packages, read as text, never run.
//!
//! **Gradle.** A `settings.gradle` or `settings.gradle.kts` names its build's
//! modules with literal `include` paths (`include ':core', 'web:api'`,
//! `include("core")`); `project(':x').projectDir = file('dir')` moves one.
//! Each included module whose folder holds a file is a package (`gradle`), and
//! so is the settings folder's own project when it has a build file and a
//! `src` folder, or a build file with no settings above it. A module's build
//! file's `project(':x')` (or `projects.x` accessor) dependencies on another
//! module are `references`, `build_scope` `test` from a test configuration.
//! An application applies `application`, Spring Boot or Android's application
//! plugin; the rest are libraries. Computed includes are noted, not guessed.
//!
//! **Maven.** Each `pom.xml` whose packaging isn't `pom` (an aggregator) is a
//! package (`maven`) named by its own `artifactId`, an application when it
//! uses `spring-boot-maven-plugin` or packages a `war`. A `<dependency>` on
//! another module's `artifactId` (one module declares it) is a `references`,
//! `build_scope` `test` in `test` scope. A folder Gradle already reads as a
//! module isn't read again for Maven.
//!
//! No contexts: the modules of a build are packages related by their
//! references, as Python's uv workspace members are.

use super::model::*;
use super::packages::{b64, join, normalize, parent_dir, record_id, text, Builder};
use super::text::encode_path;
use std::collections::{BTreeMap, BTreeSet};

pub const GRADLE: &str = "gradle";
pub const MAVEN: &str = "maven";

/// Paths named by one `include`, at most.
const INCLUDES: usize = 4096;

fn name(path: &[u8]) -> &[u8] {
    path.rsplit(|b| *b == b'/').next().unwrap_or(path)
}

pub fn gradle_id(dir: &[u8]) -> String {
    record_id(GRADLE, format!("mod:{}", b64(dir)))
}

pub fn maven_id(dir: &[u8]) -> String {
    record_id(MAVEN, format!("mod:{}", b64(dir)))
}

/// `source` with comments blanked to spaces (offsets kept): `//` to the line's
/// end and `/* */`, outside string literals.
fn uncommented(source: &str, xml: bool) -> String {
    let bytes = source.as_bytes();
    let mut out = bytes.to_vec();
    let mut i = 0;
    let mut quote: Option<u8> = None;
    let blank = |out: &mut Vec<u8>, from: usize, to: usize| {
        for b in &mut out[from..to] {
            if *b != b'\n' {
                *b = b' ';
            }
        }
    };
    while i < bytes.len() {
        if xml {
            if bytes[i..].starts_with(b"<!--") {
                let end = source[i + 4..]
                    .find("-->")
                    .map_or(bytes.len(), |e| i + 4 + e + 3);
                blank(&mut out, i, end);
                i = end;
                continue;
            }
            i += 1;
            continue;
        }
        match (quote, bytes[i]) {
            (Some(q), b'\\') if q != b'\n' => i += 2,
            (Some(q), c) if c == q || c == b'\n' => {
                quote = None;
                i += 1;
            }
            (Some(_), _) => i += 1,
            (None, b'"' | b'\'') => {
                quote = Some(bytes[i]);
                i += 1;
            }
            (None, b'/') if bytes.get(i + 1) == Some(&b'/') => {
                let end = source[i..].find('\n').map_or(bytes.len(), |e| i + e);
                blank(&mut out, i, end);
                i = end;
            }
            (None, b'/') if bytes.get(i + 1) == Some(&b'*') => {
                let end = source[i + 2..]
                    .find("*/")
                    .map_or(bytes.len(), |e| i + 2 + e + 2);
                blank(&mut out, i, end);
                i = end;
            }
            _ => i += 1,
        }
    }
    String::from_utf8(out).unwrap_or_default()
}

/// The string literals from `at`, as a statement's arguments run: within its
/// parentheses, else to the end of the line (a line ending in `,` goes on).
/// Each literal with its byte span; `computed` when an argument isn't one.
/// A string literal's text and byte span.
type Literal = (String, (usize, usize));

fn literals(text: &str, at: usize) -> (Vec<Literal>, bool) {
    let bytes = text.as_bytes();
    let mut i = at;
    while i < bytes.len() && matches!(bytes[i], b' ' | b'\t') {
        i += 1;
    }
    let parens = bytes.get(i) == Some(&b'(');
    if parens {
        i += 1;
    }
    let mut found = Vec::new();
    let mut computed = false;
    let mut depth = 0usize;
    let mut last = b',';
    while i < bytes.len() {
        let c = bytes[i];
        match c {
            b'"' | b'\'' => {
                let start = i;
                let close = text[i + 1..].find(c as char).map(|e| i + 1 + e);
                let Some(close) = close else { break };
                found.push((text[i + 1..close].to_owned(), (start, close + 1)));
                i = close + 1;
                last = c;
                continue;
            }
            b'(' => depth += 1,
            b')' if parens && depth == 0 => break,
            b')' => depth = depth.saturating_sub(1),
            b'\n' if !parens && last != b',' => break,
            b',' => {}
            b' ' | b'\t' | b'\r' | b'\n' => {
                i += 1;
                continue;
            }
            _ => computed = true,
        }
        last = c;
        i += 1;
    }
    (found, computed)
}

/// Each start of the word `word` in `text`, not part of a longer name.
fn words<'t>(text: &'t str, word: &'t str) -> impl Iterator<Item = usize> + 't {
    let bytes = text.as_bytes();
    text.match_indices(word).map(|(i, _)| i).filter(move |&i| {
        let before = i.checked_sub(1).map(|b| bytes[b]);
        let after = bytes.get(i + word.len()).copied();
        !before.is_some_and(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'.')
            && !after.is_some_and(|b| b.is_ascii_alphanumeric() || b == b'_')
    })
}

/// The line's span around byte `at`.
fn line_of(text: &str, at: usize) -> (usize, usize) {
    let start = text[..at].rfind('\n').map_or(0, |i| i + 1);
    let end = text[at..].find('\n').map_or(text.len(), |e| at + e);
    (start, end.max(start + 1).min(text.len()))
}

/// A Gradle module path (`:a:b`, `a:b`) as a folder under `root`.
fn module_dir(root: &[u8], path: &str) -> Option<Vec<u8>> {
    let relative = path.trim_start_matches(':').replace(':', "/");
    if relative.is_empty() {
        return Some(root.to_vec());
    }
    normalize(&join(root, relative.as_bytes()))
}

/// Gradle's accessor name for a path segment (`core-api` → `coreApi`), lowercased.
fn accessor(segment: &str) -> String {
    segment
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect::<String>()
        .to_ascii_lowercase()
}

struct Module {
    dir: Vec<u8>,
    /// The Gradle path (`:core`) or Maven `artifactId`.
    name: String,
    build: Option<Vec<u8>>,
    /// Where it was declared: the settings `include`, or its own build file.
    cite: (Vec<u8>, Option<(usize, usize)>),
    application: bool,
}

pub(super) struct Jvm {
    gradle: BTreeMap<Vec<u8>, Module>,
    maven: BTreeMap<Vec<u8>, Module>,
}

impl Jvm {
    pub(super) fn present(&self) -> (bool, bool) {
        (!self.gradle.is_empty(), !self.maven.is_empty())
    }

    fn kept<'a>(b: &'a Builder, path: &[u8]) -> Option<&'a str> {
        b.inventory
            .kept
            .get(path)
            .and_then(|bytes| std::str::from_utf8(bytes).ok())
    }

    fn has_files_under(b: &Builder, dir: &[u8]) -> bool {
        let prefix = if dir.is_empty() {
            Vec::new()
        } else {
            [dir, b"/"].concat()
        };
        let start = b
            .inventory
            .entries
            .partition_point(|e| e.path.as_slice() < prefix.as_slice());
        b.inventory
            .entries
            .get(start)
            .is_some_and(|e| e.path.starts_with(&prefix))
    }

    fn build_file(b: &Builder, dir: &[u8]) -> Option<Vec<u8>> {
        [b"build.gradle.kts".as_slice(), b"build.gradle"]
            .iter()
            .map(|n| join(dir, n))
            .find(|p| b.inventory.kept.contains_key(p))
    }

    /// Whether a build file applies an application plugin: Gradle's own,
    /// Spring Boot's or Android's, by id or through a version-catalog alias
    /// (`alias(libs.plugins.spring.boot)`, `libs.plugins.x.android.application`).
    fn gradle_application(source: &str) -> bool {
        [
            "'application'",
            "\"application\"",
            "`application`",
            "org.springframework.boot",
            "com.android.application",
        ]
        .iter()
        .any(|marker| source.contains(marker))
            || words(source, "libs").any(|at| {
                let alias = &source[at..];
                let end = alias
                    .find(|c: char| {
                        !(c.is_ascii_alphanumeric() || c == '.' || c == '_' || c == '-')
                    })
                    .unwrap_or(alias.len());
                let alias = &alias[..end];
                alias.starts_with("libs.plugins.")
                    && (alias.ends_with(".application") || alias.ends_with(".spring.boot"))
            })
    }

    pub(super) fn read(b: &mut Builder) -> Jvm {
        let mut gradle: BTreeMap<Vec<u8>, Module> = BTreeMap::new();
        let settings: Vec<Vec<u8>> = b
            .inventory
            .kept
            .keys()
            .filter(|p| matches!(name(p), b"settings.gradle" | b"settings.gradle.kts"))
            .cloned()
            .collect();
        let mut roots = BTreeSet::new();
        for path in &settings {
            let root = parent_dir(path);
            roots.insert(root.clone());
            let Some(source) = Self::kept(b, path) else {
                continue;
            };
            let clean = uncommented(source, false);
            // `project(':x').projectDir = file('dir')`.
            let mut moved: BTreeMap<String, Vec<u8>> = BTreeMap::new();
            for at in words(&clean, "project") {
                let (args, _) = literals(&clean, at + "project".len());
                let Some((module, _)) = args.first() else {
                    continue;
                };
                let rest = &clean[at..line_of(&clean, at).1];
                if let Some(eq) = rest.find("projectDir") {
                    let after = &rest[eq..];
                    if let Some(file) = after.find("file") {
                        let (dirs, _) = literals(rest, eq + file + 4);
                        if let Some(dir) = dirs
                            .first()
                            .and_then(|(d, _)| normalize(&join(&root, d.as_bytes())))
                        {
                            moved.insert(format!(":{}", module.trim_start_matches(':')), dir);
                        }
                    }
                }
            }
            let mut computed = false;
            let mut count = 0;
            for at in words(&clean, "include") {
                let (args, more) = literals(&clean, at + "include".len());
                computed |= more || args.is_empty();
                for (module, span) in args {
                    count += 1;
                    if count > INCLUDES {
                        break;
                    }
                    let key = format!(":{}", module.trim_start_matches(':'));
                    let Some(dir) = moved
                        .get(&key)
                        .cloned()
                        .or_else(|| module_dir(&root, &module))
                    else {
                        continue;
                    };
                    if dir == root || !Self::has_files_under(b, &dir) {
                        continue;
                    }
                    let build = Self::build_file(b, &dir);
                    let application = build
                        .as_deref()
                        .and_then(|p| Self::kept(b, p))
                        .is_some_and(Self::gradle_application);
                    gradle.entry(dir.clone()).or_insert(Module {
                        dir,
                        name: key,
                        build,
                        cite: (path.clone(), Some(span)),
                        application,
                    });
                }
            }
            if computed {
                b.note(
                    GRADLE,
                    "unsupported_construct",
                    "Some modules this settings file includes are computed, not literal; they aren't on the map.".into(),
                    Some(path.as_slice()),
                );
            }
        }
        // The settings folder's own project, or a build file with no settings
        // above it: a module when it has sources.
        let builds: Vec<Vec<u8>> = b
            .inventory
            .kept
            .keys()
            .filter(|p| matches!(name(p), b"build.gradle" | b"build.gradle.kts"))
            .cloned()
            .collect();
        for path in builds {
            let dir = parent_dir(&path);
            if gradle.contains_key(&dir) {
                continue;
            }
            let under_settings = roots.iter().any(|r| {
                r != &dir && (r.is_empty() || dir.starts_with(r) && dir.get(r.len()) == Some(&b'/'))
            });
            if under_settings || !Self::has_files_under(b, &join(&dir, b"src")) {
                continue;
            }
            let Some(source) = Self::kept(b, &path) else {
                continue;
            };
            let application = Self::gradle_application(source);
            let settings_name = settings
                .iter()
                .find(|s| parent_dir(s) == dir)
                .and_then(|s| Self::kept(b, s))
                .and_then(|s| {
                    let clean = uncommented(s, false);
                    let at = clean.find("rootProject.name")?;
                    let equals = at + clean[at..].find('=')? + 1;
                    let (names, _) = literals(&clean, equals);
                    names.into_iter().next().map(|(n, _)| n)
                });
            let fallback = String::from_utf8_lossy(name(&dir)).into_owned();
            gradle.insert(
                dir.clone(),
                Module {
                    name: settings_name.unwrap_or(if fallback.is_empty() {
                        "root project".into()
                    } else {
                        fallback
                    }),
                    cite: (path.clone(), None),
                    build: Some(path),
                    dir,
                    application,
                },
            );
        }
        // Maven: every pom.xml not an aggregator, outside Gradle's modules.
        let mut maven = BTreeMap::new();
        let poms: Vec<Vec<u8>> = b
            .inventory
            .kept
            .keys()
            .filter(|p| name(p) == b"pom.xml")
            .cloned()
            .collect();
        for path in poms {
            let dir = parent_dir(&path);
            if gradle.contains_key(&dir) {
                continue;
            }
            let Some(source) = Self::kept(b, &path) else {
                continue;
            };
            let pom = Pom::read(source);
            if pom.packaging.as_deref() == Some("pom") {
                continue;
            }
            let Some((artifact, span)) = pom.artifact.clone() else {
                b.note(
                    MAVEN,
                    "unsupported_construct",
                    "This pom.xml names no artifactId of its own.".into(),
                    Some(path.as_slice()),
                );
                continue;
            };
            maven.insert(
                dir.clone(),
                Module {
                    dir,
                    name: artifact,
                    cite: (path.clone(), Some(span)),
                    build: Some(path),
                    application: pom.application,
                },
            );
        }
        Jvm { gradle, maven }
    }

    pub(super) fn packages(&self, b: &mut Builder) {
        for (adapter, modules) in [(GRADLE, &self.gradle), (MAVEN, &self.maven)] {
            for module in modules.values() {
                let id = if adapter == GRADLE {
                    gradle_id(&module.dir)
                } else {
                    maven_id(&module.dir)
                };
                let shown = module.name.trim_start_matches(':');
                b.entity(
                    adapter,
                    id,
                    if module.application {
                        EntityKind::Application
                    } else {
                        EntityKind::Library
                    },
                    text(shown, 256, "module"),
                    vec![encode_path(&module.dir)],
                    (module.cite.0.as_slice(), module.cite.1),
                    None,
                    None,
                );
            }
        }
    }

    pub(super) fn references(&self, b: &mut Builder) {
        // Gradle: `project(':x')` and `projects.x.y` in each module's build file.
        let by_path: BTreeMap<String, &[u8]> = self
            .gradle
            .values()
            .filter(|m| m.name.starts_with(':'))
            .map(|m| (m.name.clone(), m.dir.as_slice()))
            .collect();
        let by_accessor: BTreeMap<String, Vec<&[u8]>> = {
            let mut map: BTreeMap<String, Vec<&[u8]>> = BTreeMap::new();
            for (path, dir) in &by_path {
                let key = path
                    .trim_start_matches(':')
                    .split(':')
                    .map(accessor)
                    .collect::<Vec<_>>()
                    .join(".");
                map.entry(key).or_default().push(dir);
            }
            map
        };
        for module in self.gradle.values() {
            let Some(build) = &module.build else { continue };
            let Some(source) = Self::kept(b, build) else {
                continue;
            };
            let clean = uncommented(source, false);
            let mut targets: Vec<(Vec<u8>, usize)> = Vec::new();
            for at in words(&clean, "project") {
                let (args, _) = literals(&clean, at + "project".len());
                // `project(path: ':x')` names it after `path:`.
                if let Some((path, _)) = args.first() {
                    if let Some(dir) = by_path.get(&format!(":{}", path.trim_start_matches(':'))) {
                        targets.push((dir.to_vec(), at));
                    }
                }
            }
            for at in words(&clean, "projects") {
                let rest = &clean[at + "projects".len()..];
                let Some(chain) = rest.strip_prefix('.') else {
                    continue;
                };
                let end = chain
                    .find(|c: char| !(c.is_ascii_alphanumeric() || c == '.' || c == '_'))
                    .unwrap_or(chain.len());
                let key = chain[..end].trim_end_matches('.').to_ascii_lowercase();
                if let Some([dir]) = by_accessor.get(&key).map(Vec::as_slice) {
                    targets.push((dir.to_vec(), at));
                }
            }
            for (target, at) in targets {
                if target == module.dir {
                    continue;
                }
                let line = line_of(&clean, at);
                let configuration = clean[line.0..at]
                    .trim()
                    .trim_end_matches('(')
                    .trim()
                    .to_ascii_lowercase();
                let conditions = if configuration.contains("test") {
                    vec![test_scope()]
                } else {
                    Vec::new()
                };
                b.relation(
                    GRADLE,
                    Family::References,
                    &gradle_id(&module.dir),
                    &gradle_id(&target),
                    Some((build.as_slice(), Some(line))),
                    conditions,
                );
            }
        }
        // Maven: dependencies on another module's artifactId.
        let mut by_artifact: BTreeMap<&str, Vec<&[u8]>> = BTreeMap::new();
        for module in self.maven.values() {
            by_artifact
                .entry(module.name.as_str())
                .or_default()
                .push(&module.dir);
        }
        for module in self.maven.values() {
            let Some(build) = &module.build else { continue };
            let Some(source) = Self::kept(b, build) else {
                continue;
            };
            for dependency in Pom::read(source).dependencies {
                let Some([target]) = by_artifact
                    .get(dependency.artifact.as_str())
                    .map(Vec::as_slice)
                else {
                    continue;
                };
                if *target == module.dir.as_slice() {
                    continue;
                }
                b.relation(
                    MAVEN,
                    Family::References,
                    &maven_id(&module.dir),
                    &maven_id(target),
                    Some((build.as_slice(), Some(dependency.span))),
                    if dependency.test {
                        vec![test_scope()]
                    } else {
                        Vec::new()
                    },
                );
            }
        }
    }
}

fn test_scope() -> Condition {
    Condition {
        kind: ConditionKind::BuildScope,
        subject: "test".into(),
        value: None,
        negated: false,
    }
}

struct Dependency {
    artifact: String,
    test: bool,
    span: (usize, usize),
}

/// What a `pom.xml` says of itself, read as text.
#[derive(Default)]
struct Pom {
    artifact: Option<(String, (usize, usize))>,
    packaging: Option<String>,
    application: bool,
    dependencies: Vec<Dependency>,
}

/// The first `<tag>…</tag>` in `xml[from..to]`: its text and span.
fn element(xml: &str, from: usize, to: usize, tag: &str) -> Option<(String, (usize, usize))> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let start = from + xml[from..to].find(&open)?;
    let inner = start + open.len();
    let end = inner + xml[inner..to].find(&close)?;
    Some((
        xml[inner..end].trim().to_owned(),
        (start, end + close.len()),
    ))
}

/// Each `<tag>…</tag>` block's span in `xml[from..to]`, not nested.
fn blocks(xml: &str, from: usize, to: usize, tag: &str) -> Vec<(usize, usize)> {
    let open = format!("<{tag}>");
    let close = format!("</{tag}>");
    let mut out = Vec::new();
    let mut at = from;
    while let Some(start) = xml[at..to].find(&open).map(|i| at + i) {
        let Some(end) = xml[start..to].find(&close).map(|i| start + i + close.len()) else {
            break;
        };
        out.push((start, end));
        at = end;
    }
    out
}

impl Pom {
    fn read(source: &str) -> Pom {
        let xml = uncommented(source, true);
        let len = xml.len();
        // The project's own elements: outside these sections.
        let mut hidden: Vec<(usize, usize)> = Vec::new();
        for tag in [
            "parent",
            "dependencies",
            "dependencyManagement",
            "build",
            "profiles",
            "reporting",
            "pluginRepositories",
            "repositories",
            "distributionManagement",
            "modules",
            "developers",
            "contributors",
            "licenses",
            "scm",
            "organization",
            "issueManagement",
            "ciManagement",
            "mailingLists",
            "properties",
        ] {
            hidden.extend(blocks(&xml, 0, len, tag));
        }
        let visible = |at: usize| !hidden.iter().any(|(s, e)| *s <= at && at < *e);
        let own = |tag: &str| -> Option<(String, (usize, usize))> {
            let mut from = 0;
            while let Some((value, span)) = element(&xml, from, len, tag) {
                if visible(span.0) {
                    return Some((value, span));
                }
                from = span.1;
            }
            None
        };
        let artifact = own("artifactId").filter(|(a, _)| !a.is_empty() && !a.contains("${"));
        let packaging = own("packaging").map(|(p, _)| p);
        let application = xml.contains("<artifactId>spring-boot-maven-plugin</artifactId>")
            || packaging.as_deref() == Some("war");
        // Dependencies outside `dependencyManagement` and profiles.
        let managed: Vec<(usize, usize)> = blocks(&xml, 0, len, "dependencyManagement")
            .into_iter()
            .chain(blocks(&xml, 0, len, "profiles"))
            .chain(blocks(&xml, 0, len, "build"))
            .collect();
        let mut dependencies = Vec::new();
        for (start, end) in blocks(&xml, 0, len, "dependency") {
            if managed.iter().any(|(s, e)| *s <= start && start < *e) {
                continue;
            }
            let Some((artifact, _)) = element(&xml, start, end, "artifactId") else {
                continue;
            };
            let test = element(&xml, start, end, "scope").is_some_and(|(s, _)| s == "test");
            dependencies.push(Dependency {
                artifact,
                test,
                span: (start, end),
            });
        }
        Pom {
            artifact,
            packaging,
            application,
            dependencies,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::architecture::inventory::{Entry, Inventory, Kind, Stats};
    use crate::architecture::packages::{Budget, Declarations};

    fn declarations(files: &[(&str, &str)]) -> Declarations {
        let mut sorted: Vec<(String, Vec<u8>)> = files
            .iter()
            .map(|(p, c)| (p.to_string(), c.as_bytes().to_vec()))
            .collect();
        sorted.sort();
        let entries = sorted
            .iter()
            .map(|(path, bytes)| Entry {
                path: path.as_bytes().to_vec(),
                kind: Kind::Regular {
                    digest: [7; 32],
                    size: bytes.len() as u64,
                    executable: false,
                    oversized: false,
                },
            })
            .collect();
        let kept = sorted
            .into_iter()
            .filter(|(p, _)| crate::architecture::inventory::is_declaration(p.as_bytes()))
            .map(|(p, b)| (p.into_bytes(), b))
            .collect();
        let inventory = Inventory {
            entries,
            kept,
            head: String::new(),
            index_sha256: String::new(),
            stamps_sha256: String::new(),
            stats: Stats::default(),
            peripheral: Default::default(),
            attributes_unread: false,
        };
        crate::architecture::packages::declarations(
            &inventory,
            Budget {
                entities: 40_000,
                relations: 80_000,
                bytes: 40 * 1024 * 1024,
            },
        )
    }

    #[test]
    fn gradle_and_maven_modules_are_packages_with_their_references() {
        let out = declarations(&[
            ("settings.gradle.kts", "rootProject.name = \"shop\"\ninclude(\":core\", \":web\")\ninclude(\":tools:gen\") // include(\":old\")\n"),
            ("build.gradle.kts", "plugins { java }\n"),
            ("core/build.gradle.kts", "plugins { `java-library` }\n"),
            ("core/src/main/java/a/Core.java", "package a;"),
            ("web/build.gradle.kts", "plugins { id(\"org.springframework.boot\") }\ndependencies {\n  implementation(project(\":core\"))\n  testImplementation(projects.tools.gen)\n}\n"),
            ("web/src/main/java/a/Web.java", "package a;"),
            ("tools/gen/build.gradle", "apply plugin: 'java'\n"),
            ("tools/gen/src/Gen.java", ""),
            ("old/build.gradle", ""),
            ("old/src/Old.java", ""),
            ("svc/pom.xml", "<project><artifactId>svc</artifactId><dependencies><dependency><artifactId>lib</artifactId><scope>test</scope></dependency></dependencies><build><plugins><plugin><artifactId>spring-boot-maven-plugin</artifactId></plugin></plugins></build></project>"),
            ("svc/src/S.java", ""),
            ("lib/pom.xml", "<project><artifactId>lib</artifactId></project>"),
            ("lib/src/L.java", ""),
            ("pom.xml", "<project><artifactId>parent</artifactId><packaging>pom</packaging><modules><module>svc</module></modules></project>"),
        ]);
        let mut modules: Vec<(String, String, EntityKind)> = out
            .entities
            .iter()
            .filter(|e| e.adapter == GRADLE || e.adapter == MAVEN)
            .map(|e| (e.adapter.clone(), e.name.clone(), e.kind))
            .collect();
        modules.sort_by(|a, b| (&a.0, &a.1).cmp(&(&b.0, &b.1)));
        assert_eq!(
            modules,
            [
                ("gradle".into(), "core".into(), EntityKind::Library),
                ("gradle".into(), "tools:gen".into(), EntityKind::Library),
                ("gradle".into(), "web".into(), EntityKind::Application),
                ("maven".into(), "lib".into(), EntityKind::Library),
                ("maven".into(), "svc".into(), EntityKind::Application),
            ]
        );
        let names: BTreeMap<&str, &str> = out
            .entities
            .iter()
            .map(|e| (e.id.as_str(), e.name.as_str()))
            .collect();
        let mut references: Vec<(&str, &str, Vec<&str>)> = out
            .relations
            .iter()
            .filter(|r| r.family == Family::References)
            .map(|r| {
                (
                    names[r.source.as_str()],
                    names[r.target.as_str()],
                    r.conditions.iter().map(|c| c.subject.as_str()).collect(),
                )
            })
            .collect();
        references.sort();
        assert_eq!(
            references,
            [
                ("svc", "lib", vec!["test"]),
                ("web", "core", vec![]),
                ("web", "tools:gen", vec!["test"])
            ]
        );
    }

    #[test]
    fn literals_follow_parentheses_lines_and_commas() {
        let (found, computed) = literals(" ':a', \":b:c\"\nrest", 0);
        assert_eq!(
            found.iter().map(|f| f.0.as_str()).collect::<Vec<_>>(),
            [":a", ":b:c"]
        );
        assert!(!computed);
        let (found, computed) = literals("(\n  \"a\",\n  \"b\"\n)\nnext", 0);
        assert_eq!(found.len(), 2);
        assert!(!computed);
        let (found, computed) = literals(" ':a',\n  ':b'\n':c'", 0);
        assert_eq!(found.len(), 2);
        assert!(!computed);
        let (_, computed) = literals("(*modules.toTypedArray())", 0);
        assert!(computed);
    }

    #[test]
    fn comments_are_blanked_outside_strings() {
        let clean = uncommented(
            "include ':a' // include ':b'\n/* include ':c' */ x = \"//kept\"",
            false,
        );
        assert!(clean.contains("':a'") && !clean.contains("':b'") && !clean.contains("':c'"));
        assert!(clean.contains("//kept"));
        assert_eq!(
            clean.len(),
            "include ':a' // include ':b'\n/* include ':c' */ x = \"//kept\"".len()
        );
        let xml = uncommented("<a><!-- <artifactId>x</artifactId> --><b/></a>", true);
        assert!(!xml.contains("artifactId"));
    }

    #[test]
    fn a_pom_names_its_own_artifact_and_its_dependencies() {
        let pom = Pom::read(
            "<project><parent><artifactId>parent</artifactId></parent>\n\
             <artifactId>web</artifactId><packaging>jar</packaging>\n\
             <dependencyManagement><dependencies><dependency><artifactId>managed</artifactId></dependency></dependencies></dependencyManagement>\n\
             <dependencies><dependency><groupId>g</groupId><artifactId>core</artifactId></dependency>\n\
             <dependency><artifactId>testkit</artifactId><scope>test</scope></dependency></dependencies>\n\
             <build><plugins><plugin><artifactId>spring-boot-maven-plugin</artifactId></plugin></plugins></build></project>",
        );
        assert_eq!(pom.artifact.as_ref().map(|a| a.0.as_str()), Some("web"));
        assert_eq!(pom.packaging.as_deref(), Some("jar"));
        assert!(pom.application);
        let deps: Vec<_> = pom
            .dependencies
            .iter()
            .map(|d| (d.artifact.as_str(), d.test))
            .collect();
        assert_eq!(deps, [("core", false), ("testkit", true)]);
    }

    #[test]
    fn module_paths_and_accessors() {
        assert_eq!(module_dir(b"", ":core"), Some(b"core".to_vec()));
        assert_eq!(
            module_dir(b"java", "web:api"),
            Some(b"java/web/api".to_vec())
        );
        assert_eq!(module_dir(b"", ":"), Some(Vec::new()));
        assert_eq!(accessor("core-api"), "coreapi");
        assert_eq!(
            words("include x; includeBuild y; myinclude z", "include").count(),
            1
        );
        assert!(Jvm::gradle_application(
            "plugins {\n  alias(libs.plugins.nowinandroid.android.application)\n}"
        ));
        assert!(Jvm::gradle_application(
            "plugins { alias(libs.plugins.spring.boot) }"
        ));
        assert!(!Jvm::gradle_application(
            "plugins { alias(libs.plugins.nowinandroid.android.library) }"
        ));
    }
}
