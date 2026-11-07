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

/// A string literal's text and byte span.
type Literal = (String, (usize, usize));

/// How far one statement's arguments are read (N7b review: hostile files
/// stay linear: a caller skips the matches inside what was read).
const WINDOW: usize = 64 * 1024;

/// The string literals from `at`, as a statement's arguments run: within its
/// parentheses, else to the end of the line (a line ending in `,` goes on),
/// at most `WINDOW` bytes. Each literal with its byte span; `computed` when
/// an argument isn't one (or the window ran out); and where reading stopped.
fn literals(text: &str, at: usize) -> (Vec<Literal>, bool, usize) {
    let bytes = text.as_bytes();
    let limit = (at + WINDOW).min(bytes.len());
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
    while i < limit {
        let c = bytes[i];
        match c {
            b'"' | b'\'' => {
                let start = i;
                let close = bytes[i + 1..limit]
                    .iter()
                    .position(|b| *b == c || *b == b'\n')
                    .map(|e| i + 1 + e)
                    .filter(|e| bytes[*e] == c);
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
    if i >= limit && limit < bytes.len() {
        computed = true;
    }
    (found, computed, i)
}

/// `text`'s newline positions, for line spans in logarithmic time.
struct Lines(Vec<usize>);

impl Lines {
    fn new(text: &str) -> Lines {
        Lines(
            text.bytes()
                .enumerate()
                .filter(|(_, b)| *b == b'\n')
                .map(|(i, _)| i)
                .collect(),
        )
    }
    /// The span of the line holding byte `at` (without its newline).
    fn span(&self, text: &str, at: usize) -> (usize, usize) {
        let i = self.0.partition_point(|n| *n < at);
        let start = if i == 0 { 0 } else { self.0[i - 1] + 1 };
        let end = self.0.get(i).copied().unwrap_or(text.len());
        (start, end.max(start + 1).min(text.len()))
    }
}

/// `at` moved back to a character boundary of `text`.
fn boundary(text: &str, mut at: usize) -> usize {
    at = at.min(text.len());
    while !text.is_char_boundary(at) {
        at -= 1;
    }
    at
}

/// Sorted, merged byte spans; whether one covers a position, by bisection.
struct Spans(Vec<(usize, usize)>);

impl Spans {
    fn new(mut spans: Vec<(usize, usize)>) -> Spans {
        spans.sort_unstable();
        let mut merged: Vec<(usize, usize)> = Vec::with_capacity(spans.len());
        for (start, end) in spans {
            match merged.last_mut() {
                Some(last) if start <= last.1 => last.1 = last.1.max(end),
                _ => merged.push((start, end)),
            }
        }
        Spans(merged)
    }
    fn covers(&self, at: usize) -> bool {
        let i = self.0.partition_point(|(start, _)| *start <= at);
        i > 0 && at < self.0[i - 1].1
    }
}

/// The plugins a Gradle build file applies (N7b review): ids and catalog
/// aliases in `plugins { }`, a bare `application` there, and `apply plugin:`.
/// A statement with `apply false` applies nothing.
fn applied_plugins(clean: &str) -> Vec<String> {
    let bytes = clean.as_bytes();
    let mut applied = Vec::new();
    for at in words(clean, "plugins") {
        let mut i = at + "plugins".len();
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if bytes.get(i) != Some(&b'{') {
            continue;
        }
        let start = i + 1;
        let mut depth = 1usize;
        // The closing brace's own index (ASCII, so a char boundary), else
        // the end (N7b review: `end - 1` could fall inside a character).
        let mut close = clean.len();
        for (offset, byte) in bytes[start..].iter().enumerate() {
            match byte {
                b'{' => depth += 1,
                b'}' => {
                    depth -= 1;
                    if depth == 0 {
                        close = start + offset;
                        break;
                    }
                }
                _ => {}
            }
        }
        let block = &clean[start..close];
        for statement in block.split(['\n', ';']) {
            let statement = statement.trim();
            let words: Vec<&str> = statement.split_whitespace().collect();
            if words.windows(2).any(|w| w == ["apply", "false"]) {
                continue;
            }
            if matches!(statement, "application" | "`application`") {
                applied.push("application".into());
                continue;
            }
            if let Some(rest) = statement.strip_prefix("id") {
                if let Some((id, _)) = literals(rest, 0).0.into_iter().next() {
                    applied.push(id);
                }
            } else if let Some(rest) = statement.strip_prefix("alias") {
                let alias: String = rest
                    .trim_start_matches(|c: char| c == '(' || c.is_whitespace())
                    .chars()
                    .take_while(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '_' | '-'))
                    .collect();
                if let Some(alias) = alias.strip_prefix("libs.plugins.") {
                    applied.push(format!("alias:{alias}"));
                }
            }
        }
        break;
    }
    // `apply plugin: 'x'`, `apply(plugin = "x")`.
    for at in words(clean, "apply") {
        let rest = &clean[at + "apply".len()..boundary(clean, at + 256)];
        if let Some(plugin) = rest.find("plugin") {
            if rest[..plugin]
                .trim_matches(|c: char| c == '(' || c.is_whitespace())
                .is_empty()
            {
                let after = &rest[plugin + "plugin".len()..];
                let after =
                    after.trim_start_matches(|c: char| c == ':' || c == '=' || c.is_whitespace());
                if let Some((id, _)) = literals(after, 0).0.into_iter().next() {
                    applied.push(id);
                }
            }
        }
    }
    applied
}

/// Whether a build file's plugins make its module an application: Gradle's
/// `application`, Spring Boot's, Android's application plugin, by id or a
/// catalog alias ending in `.application` or `.spring.boot`.
fn gradle_application(clean: &str) -> bool {
    applied_plugins(clean)
        .iter()
        .any(|plugin| match plugin.strip_prefix("alias:") {
            Some(alias) => {
                alias.ends_with(".application")
                    || alias == "spring.boot"
                    || alias.ends_with(".spring.boot")
            }
            None => matches!(
                plugin.as_str(),
                "application" | "org.springframework.boot" | "com.android.application"
            ),
        })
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
    /// Gradle: the folder of the build it belongs to (its settings', or its
    /// own for a build without settings); paths resolve inside it only.
    root: Vec<u8>,
    /// Maven: its `groupId` (or its parent's), and its dependencies.
    group: Option<String>,
    dependencies: Vec<Dependency>,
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

    /// A build file's application plugin, read without its comments.
    fn applies_application(b: &Builder, build: Option<&[u8]>) -> bool {
        build
            .and_then(|p| Self::kept(b, p))
            .is_some_and(|source| gradle_application(&uncommented(source, false)))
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
            let lines = Lines::new(&clean);
            // `project(':x').projectDir = file('dir')`.
            let mut moved: BTreeMap<String, Vec<u8>> = BTreeMap::new();
            let mut read_to = 0;
            for at in words(&clean, "project") {
                if at < read_to {
                    continue;
                }
                let (args, _, end) = literals(&clean, at + "project".len());
                read_to = end;
                let Some((module, _)) = args.first() else {
                    continue;
                };
                let line_end = lines.span(&clean, at).1;
                let rest = &clean[at..boundary(&clean, line_end.min(at + 512))];
                if let Some(eq) = rest.find("projectDir") {
                    let after = &rest[eq..];
                    if let Some(file) = after.find("file") {
                        let (dirs, _, _) = literals(rest, eq + file + 4);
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
            let mut read_to = 0;
            for at in words(&clean, "include") {
                if at < read_to {
                    continue;
                }
                let (args, more, end) = literals(&clean, at + "include".len());
                read_to = end;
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
                    let application = Self::applies_application(b, build.as_deref());
                    gradle.entry(dir.clone()).or_insert(Module {
                        dir,
                        name: key,
                        build,
                        cite: (path.clone(), Some(span)),
                        application,
                        root: root.clone(),
                        group: None,
                        dependencies: Vec::new(),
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
            if Self::kept(b, &path).is_none() {
                continue;
            }
            let application = Self::applies_application(b, Some(&path));
            let settings_name = settings
                .iter()
                .find(|s| parent_dir(s) == dir)
                .and_then(|s| Self::kept(b, s))
                .and_then(|s| {
                    let clean = uncommented(s, false);
                    let at = clean.find("rootProject.name")?;
                    let line = &clean[at..boundary(&clean, at + 512)];
                    let equals = at + line.find('=')? + 1;
                    let (names, _, _) = literals(&clean, equals);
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
                    root: dir.clone(),
                    dir,
                    application,
                    group: None,
                    dependencies: Vec::new(),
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
                    root: Vec::new(),
                    group: pom.group,
                    dependencies: pom.dependencies,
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
        // Gradle: `project(':x')` and `projects.x.y` in each module's build
        // file, resolved inside the module's own build only (N7b review: two
        // builds of one repository may both have `:lib`); a path or accessor
        // two modules of one build share is ambiguous, never a reference.
        let mut by_path: BTreeMap<(&[u8], String), Vec<&[u8]>> = BTreeMap::new();
        let mut by_accessor: BTreeMap<(&[u8], String), Vec<&[u8]>> = BTreeMap::new();
        for m in self.gradle.values().filter(|m| m.name.starts_with(':')) {
            by_path
                .entry((m.root.as_slice(), m.name.clone()))
                .or_default()
                .push(&m.dir);
            let key = m
                .name
                .trim_start_matches(':')
                .split(':')
                .map(accessor)
                .collect::<Vec<_>>()
                .join(".");
            by_accessor
                .entry((m.root.as_slice(), key))
                .or_default()
                .push(&m.dir);
        }
        let only = |found: Option<&Vec<&[u8]>>| match found.map(Vec::as_slice) {
            Some([dir]) => Some(dir.to_vec()),
            _ => None,
        };
        for module in self.gradle.values() {
            let Some(build) = &module.build else { continue };
            let Some(source) = Self::kept(b, build) else {
                continue;
            };
            let clean = uncommented(source, false);
            let lines = Lines::new(&clean);
            let root = module.root.as_slice();
            let mut targets: Vec<(Vec<u8>, usize)> = Vec::new();
            let mut read_to = 0;
            for at in words(&clean, "project") {
                if at < read_to {
                    continue;
                }
                let (args, _, end) = literals(&clean, at + "project".len());
                read_to = end;
                // `project(path: ':x')` names it after `path:`.
                if let Some((path, _)) = args.first() {
                    let key = format!(":{}", path.trim_start_matches(':'));
                    if let Some(dir) = only(by_path.get(&(root, key))) {
                        targets.push((dir, at));
                    }
                }
            }
            for at in words(&clean, "projects") {
                let rest = &clean[at + "projects".len()..boundary(&clean, at + 1024)];
                let Some(chain) = rest.strip_prefix('.') else {
                    continue;
                };
                let end = chain
                    .find(|c: char| !(c.is_ascii_alphanumeric() || c == '.' || c == '_'))
                    .unwrap_or(chain.len());
                let key = chain[..end].trim_end_matches('.').to_ascii_lowercase();
                if let Some(dir) = only(by_accessor.get(&(root, key))) {
                    targets.push((dir, at));
                }
            }
            for (target, at) in targets {
                if target == module.dir {
                    continue;
                }
                let line = lines.span(&clean, at);
                // The configuration just before the call (`testImplementation(`).
                let configuration = clean[boundary(&clean, line.0.max(at.saturating_sub(256)))..at]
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
        // Maven: dependencies on another module's artifactId, of the same
        // groupId when both say one (N7b review: `com.google.zxing:core`
        // isn't a local module named `core`).
        let mut by_artifact: BTreeMap<&str, Vec<&Module>> = BTreeMap::new();
        for module in self.maven.values() {
            by_artifact
                .entry(module.name.as_str())
                .or_default()
                .push(module);
        }
        for module in self.maven.values() {
            let Some(build) = &module.build else { continue };
            for dependency in &module.dependencies {
                let group = match dependency.group.as_deref() {
                    Some("${project.groupId}") | Some("${pom.groupId}") => module.group.clone(),
                    other => other.map(str::to_owned),
                };
                let candidates: Vec<&&Module> = by_artifact
                    .get(dependency.artifact.as_str())
                    .into_iter()
                    .flatten()
                    .filter(|target| match (&group, &target.group) {
                        (Some(a), Some(b)) => a == b,
                        _ => true,
                    })
                    .collect();
                let [target] = candidates.as_slice() else {
                    continue;
                };
                if target.dir == module.dir {
                    continue;
                }
                b.relation(
                    MAVEN,
                    Family::References,
                    &maven_id(&module.dir),
                    &maven_id(&target.dir),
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
    group: Option<String>,
    test: bool,
    span: (usize, usize),
}

/// What a `pom.xml` says of itself, read as text.
#[derive(Default)]
struct Pom {
    artifact: Option<(String, (usize, usize))>,
    /// Its own `groupId`, else its parent's.
    group: Option<String>,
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
        let parent = blocks(&xml, 0, len, "parent").into_iter().next();
        let hidden = Spans::new(hidden);
        let visible = |at: usize| !hidden.covers(at);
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
        let group = own("groupId")
            .or_else(|| parent.and_then(|(start, end)| element(&xml, start, end, "groupId")))
            .map(|(g, _)| g)
            .filter(|g| !g.is_empty() && !g.contains("${"));
        let application = xml.contains("<artifactId>spring-boot-maven-plugin</artifactId>")
            || packaging.as_deref() == Some("war");
        // Dependencies outside `dependencyManagement` and profiles.
        let managed = Spans::new(
            blocks(&xml, 0, len, "dependencyManagement")
                .into_iter()
                .chain(blocks(&xml, 0, len, "profiles"))
                .chain(blocks(&xml, 0, len, "build"))
                .collect(),
        );
        let mut dependencies = Vec::new();
        for (start, end) in blocks(&xml, 0, len, "dependency") {
            if managed.covers(start) {
                continue;
            }
            let Some((artifact, _)) = element(&xml, start, end, "artifactId") else {
                continue;
            };
            let test = element(&xml, start, end, "scope").is_some_and(|(s, _)| s == "test");
            let group = element(&xml, start, end, "groupId").map(|(g, _)| g);
            dependencies.push(Dependency {
                artifact,
                group,
                test,
                span: (start, end),
            });
        }
        Pom {
            artifact,
            group,
            packaging,
            application,
            dependencies,
        }
    }
}

#[cfg(test)]
#[path = "jvm_tests.rs"]
mod tests;
