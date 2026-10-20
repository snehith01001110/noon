//! SM10.2: a bounded, hand-written Dockerfile reader. It understands only what the
//! map claims: stages (`FROM … AS name`), `COPY`/`ADD` sources and destinations
//! (with `--from`), `WORKDIR`, and `ARG`/`ENV` names. `RUN` is opaque: it is
//! recorded by position, never interpreted, so nothing a build step writes is
//! inferred. Nothing is executed or substituted; a path that interpolates a
//! variable withholds only the claim that needs it.

pub const MAX_INSTRUCTIONS: usize = 10_000;
pub const MAX_STAGES: usize = 128;
const MAX_ARGUMENTS: usize = 256;

/// One `COPY` or `ADD`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Copy {
    /// `--from=` as written: a stage name, a stage index or an image reference.
    pub from: Option<String>,
    pub sources: Vec<String>,
    /// The absolute image destination after `WORKDIR`, or None when it
    /// interpolates a variable or cannot be resolved.
    pub destination: Option<String>,
    /// Whether the destination names a directory (trailing `/`, several sources).
    pub into_directory: bool,
    /// `ADD`, which may fetch URLs or unpack archives: never mapped to sources.
    pub add: bool,
    pub at: usize,
}

/// A stage's `ARG name[=default]`. A default is kept only when it is empty or a
/// root-relative path (what a same-origin base URL can be); any other default is
/// opaque, so no value that could be a secret is ever held.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Arg {
    pub name: String,
    pub default: ArgDefault,
    pub at: usize,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ArgDefault {
    /// `ARG NAME`: unset unless a build argument sets it.
    Unset,
    /// `ARG NAME=` or `ARG NAME=/path`.
    Relative(String),
    Opaque,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Stage {
    pub name: Option<String>,
    /// The base as written (`FROM <base>`): an image or an earlier stage.
    pub base: String,
    pub at: usize,
    pub copies: Vec<Copy>,
    /// Offsets of `RUN` instructions (opaque).
    pub runs: Vec<usize>,
    /// Their text (at most 4 KiB each), held only to see which variables a
    /// command mentions; never analyzed or published.
    pub run_texts: Vec<String>,
    /// The working directory at the end of the stage (U+0001 when unknown); a
    /// stage built on this one starts there.
    pub workdir: String,
    /// Names `ENV` sets in this stage (values are never kept).
    pub env: Vec<String>,
    /// `ARG` declarations of this stage, in order (SM14.3).
    pub args: Vec<Arg>,
    /// The stage's last `CMD` and `ENTRYPOINT` words, as written.
    pub command: Option<Vec<String>>,
    pub entrypoint: Option<Vec<String>>,
    /// The stage's last literal `LABEL org.opencontainers.image.title` (SM25).
    pub title: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Dockerfile {
    pub stages: Vec<Stage>,
    /// Instructions that were not understood, by offset (for coverage notes).
    pub unsupported: Vec<usize>,
}

impl Dockerfile {
    /// The stage a build produces: `target` when given, otherwise the last.
    pub fn built(&self, target: Option<&str>) -> Option<usize> {
        match target {
            Some(name) => self.stage(name),
            None => self.stages.len().checked_sub(1),
        }
    }

    /// A stage named (or numbered) by `reference` that is declared before stage
    /// `before`; a FROM or COPY --from can only use earlier stages.
    pub fn stage_before(&self, reference: &str, before: usize) -> Option<usize> {
        self.stage(reference).filter(|i| *i < before)
    }

    /// A stage by name (case-insensitive, as Docker resolves them) or index.
    pub fn stage(&self, name: &str) -> Option<usize> {
        if let Ok(index) = name.parse::<usize>() {
            return (index < self.stages.len()).then_some(index);
        }
        self.stages.iter().position(|s| {
            s.name
                .as_deref()
                .is_some_and(|n| n.eq_ignore_ascii_case(name))
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Failure {
    pub line: usize,
    pub reason: String,
}

/// A logical instruction: continuation lines joined, with its starting offset.
struct Logical {
    text: String,
    at: usize,
}

fn line_of(source: &[u8], at: usize) -> usize {
    source[..at.min(source.len())]
        .iter()
        .filter(|b| **b == b'\n')
        .count()
        + 1
}

/// Splits the file into logical instructions: comments and blank lines dropped,
/// continuations joined, heredoc bodies (`<<EOF`) skipped as opaque.
fn logical_lines(text: &str) -> Result<Vec<Logical>, Failure> {
    let mut escape = '\\';
    let mut out: Vec<Logical> = Vec::new();
    let mut current: Option<Logical> = None;
    let mut heredocs: std::collections::VecDeque<String> = std::collections::VecDeque::new();
    let mut directives = true;
    let mut offset = 0;
    for raw in text.split_inclusive('\n') {
        let at = offset;
        offset += raw.len();
        let line = raw.trim_end_matches(['\n', '\r']);
        if let Some(terminator) = heredocs.front() {
            if line.trim_start_matches('\t') == terminator {
                heredocs.pop_front();
            }
            continue;
        }
        let trimmed = line.trim_start();
        if let Some(comment) = trimmed.strip_prefix('#') {
            // Parser directives come first: `# escape=` changes the escape character.
            if directives && current.is_none() {
                let body = comment.trim();
                if let Some((key, value)) = body.split_once('=') {
                    if key.trim().eq_ignore_ascii_case("escape") {
                        match value.trim() {
                            "`" => escape = '`',
                            "\\" => escape = '\\',
                            _ => {}
                        }
                    }
                    continue;
                }
            }
            if current.is_none() {
                directives = false;
                continue;
            }
            continue; // a comment inside a continuation is dropped
        }
        if trimmed.is_empty() {
            continue;
        }
        directives = false;
        let (body, continues) = match line.trim_end().strip_suffix(escape) {
            Some(body) => (body, true),
            None => (line, false),
        };
        match &mut current {
            Some(logical) => {
                logical.text.push(' ');
                logical.text.push_str(body.trim());
            }
            None => {
                current = Some(Logical {
                    text: body.trim().to_owned(),
                    at: at + (line.len() - trimmed.len()),
                })
            }
        }
        if !continues {
            let logical = current.take().expect("set above");
            heredocs.extend(heredoc_terminators(&logical.text));
            out.push(logical);
            if out.len() > MAX_INSTRUCTIONS {
                return Err(Failure {
                    line: 1,
                    reason: "the file has too many instructions".into(),
                });
            }
        }
    }
    if let Some(logical) = current {
        out.push(logical);
    }
    Ok(out)
}

/// `<<EOF`, `<<-EOF`, `<<"EOF"` and `<<'EOF'` terminators, in order. As in
/// BuildKit, only `RUN`, `COPY` and `ADD` take heredocs, and only a word that
/// starts with `<<` opens one (so `$((1<<2))` does not).
fn heredoc_terminators(text: &str) -> Vec<String> {
    let mut words = text.split_whitespace();
    let keyword = words.next().unwrap_or("").to_ascii_uppercase();
    if !matches!(keyword.as_str(), "RUN" | "COPY" | "ADD") {
        return Vec::new();
    }
    words
        .filter_map(|word| {
            let word = word.strip_prefix("<<")?;
            let word = word.strip_prefix('-').unwrap_or(word);
            let word = word.trim_matches(['"', '\'']);
            let end = word
                .find(|c: char| !(c.is_ascii_alphanumeric() || c == '_'))
                .unwrap_or(word.len());
            (end > 0).then(|| word[..end].to_owned())
        })
        .collect()
}

/// Arguments in JSON (`["a", "b"]`) or shell form (whitespace, simple quotes).
fn arguments(text: &str) -> Vec<String> {
    let trimmed = text.trim();
    if trimmed.starts_with('[') {
        if let Ok(list) = serde_json::from_str::<Vec<String>>(trimmed) {
            return list.into_iter().take(MAX_ARGUMENTS).collect();
        }
    }
    let mut out = Vec::new();
    let mut word = String::new();
    let mut quote: Option<char> = None;
    let mut started = false;
    for c in trimmed.chars() {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), c) => word.push(c),
            (None, '"' | '\'') => {
                quote = Some(c);
                started = true;
            }
            (None, c) if c.is_whitespace() => {
                if started || !word.is_empty() {
                    out.push(std::mem::take(&mut word));
                    started = false;
                }
            }
            (None, c) => word.push(c),
        }
        if out.len() >= MAX_ARGUMENTS {
            break;
        }
    }
    if started || !word.is_empty() {
        out.push(word);
    }
    out
}

/// Joins `path` onto the absolute `base` and normalizes `.` and `..`.
pub fn absolute(base: &str, path: &str) -> String {
    let joined = if path.starts_with('/') {
        path.to_owned()
    } else {
        format!("{}/{path}", base.trim_end_matches('/'))
    };
    let mut parts: Vec<&str> = Vec::new();
    for part in joined.split('/') {
        match part {
            "" | "." => {}
            ".." => {
                parts.pop();
            }
            p => parts.push(p),
        }
    }
    format!("/{}", parts.join("/"))
}

/// Whether a FROM base can name an image or a stage: `scratch`, `python:3.14`,
/// `ghcr.io/org/app@sha256:…`, `${BASE}`, `builder`; never `=`, a quoted word or
/// one with punctuation no reference allows.
fn plausible_image_reference(base: &str) -> bool {
    let bytes = base.as_bytes();
    bytes
        .first()
        .is_some_and(|b| b.is_ascii_alphanumeric() || *b == b'$')
        && bytes.iter().all(|b| {
            b.is_ascii_alphanumeric()
                || matches!(
                    b,
                    b'.' | b'_' | b'-' | b':' | b'/' | b'@' | b'$' | b'{' | b'}'
                )
        })
}

pub fn parse(source: &[u8]) -> Result<Dockerfile, Failure> {
    let text = std::str::from_utf8(source).map_err(|_| Failure {
        line: 1,
        reason: "the file is not UTF-8".into(),
    })?;
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    let shift = source.len() - text.len();
    let mut file = Dockerfile::default();
    let mut workdir = String::from("/");
    for logical in logical_lines(text)? {
        let at = shift + logical.at;
        let (keyword, rest) = logical
            .text
            .split_once(char::is_whitespace)
            .unwrap_or((&logical.text, ""));
        let keyword = keyword.to_ascii_uppercase();
        let rest = rest.trim();
        if keyword != "FROM" && keyword != "ARG" && file.stages.is_empty() {
            file.unsupported.push(at);
            continue;
        }
        match keyword.as_str() {
            "FROM" => {
                if file.stages.len() >= MAX_STAGES {
                    return Err(Failure {
                        line: line_of(source, at),
                        reason: "the file has too many stages".into(),
                    });
                }
                let words: Vec<String> = arguments(rest)
                    .into_iter()
                    .filter(|w| !w.starts_with("--"))
                    .collect();
                let Some(base) = words.first().cloned() else {
                    file.unsupported.push(at);
                    continue;
                };
                // `from = …` in a source file, or a sentence starting with "from"
                // in a document, names no image or stage (MR2).
                if !plausible_image_reference(&base) {
                    file.unsupported.push(at);
                    continue;
                }
                let name = match words.get(1).map(|w| w.to_ascii_uppercase()) {
                    Some(ref k) if k == "AS" => words.get(2).cloned(),
                    _ => None,
                };
                // A stage built on an earlier one starts in that stage's working
                // directory; an image's own WORKDIR is unknown, so relative
                // destinations are withheld until an absolute WORKDIR appears.
                if let Some(previous) = file.stages.last_mut() {
                    previous.workdir = workdir.clone();
                }
                let earlier = file.stages.iter().rev().find(|s| {
                    s.name
                        .as_deref()
                        .is_some_and(|n| n.eq_ignore_ascii_case(&base))
                });
                workdir = earlier.map_or_else(|| String::from("\u{1}"), |s| s.workdir.clone());
                file.stages.push(Stage {
                    name,
                    base,
                    at,
                    copies: Vec::new(),
                    runs: Vec::new(),
                    workdir: String::new(),
                    env: Vec::new(),
                    args: Vec::new(),
                    run_texts: Vec::new(),
                    command: None,
                    entrypoint: None,
                    title: None,
                });
            }
            "WORKDIR" => {
                let path = arguments(rest).into_iter().next().unwrap_or_default();
                workdir = if path.contains('$') || path.is_empty() {
                    String::from("\u{1}") // unknown from here on
                } else if workdir.starts_with('\u{1}') && !path.starts_with('/') {
                    workdir
                } else {
                    absolute(&workdir, &path)
                };
            }
            "COPY" | "ADD" => {
                let mut words = arguments(rest);
                let mut from = None;
                words.retain(|w| match w.strip_prefix("--") {
                    Some(flag) => {
                        if let Some(value) = flag.strip_prefix("from=") {
                            from = Some(value.to_owned());
                        }
                        false
                    }
                    None => true,
                });
                if words.len() < 2 || words.iter().any(|w| w.starts_with("<<")) {
                    file.unsupported.push(at);
                    continue;
                }
                let destination_text = words.pop().expect("two or more");
                let into_directory = destination_text.ends_with('/') || words.len() > 1;
                let destination = if destination_text.contains('$')
                    || (workdir.starts_with('\u{1}') && !destination_text.starts_with('/'))
                {
                    None
                } else {
                    Some(absolute(&workdir, &destination_text))
                };
                let stage = file.stages.last_mut().expect("checked above");
                stage.copies.push(Copy {
                    from,
                    sources: words,
                    destination,
                    into_directory,
                    add: keyword == "ADD",
                    at,
                });
            }
            "RUN" => {
                let stage = file.stages.last_mut().expect("checked above");
                stage.runs.push(at);
                let mut text = rest.to_owned();
                if text.len() > 4096 {
                    let mut end = 4096;
                    while !text.is_char_boundary(end) {
                        end -= 1;
                    }
                    text.truncate(end);
                }
                stage.run_texts.push(text);
            }
            "ENV" => {
                let words = arguments(rest);
                let names: Vec<String> = if words.first().is_some_and(|w| w.contains('=')) {
                    words
                        .iter()
                        .filter_map(|w| w.split_once('=').map(|(k, _)| k.to_owned()))
                        .collect()
                } else {
                    words.into_iter().take(1).collect()
                };
                let stage = file.stages.last_mut().expect("checked above");
                for name in names {
                    if stage.env.len() < 256 && !name.is_empty() && !name.contains('$') {
                        stage.env.push(name);
                    }
                }
            }
            "CMD" => file.stages.last_mut().expect("checked above").command = Some(arguments(rest)),
            "ENTRYPOINT" => {
                file.stages.last_mut().expect("checked above").entrypoint = Some(arguments(rest))
            }
            "ARG" => {
                // Arguments before the first FROM are global; only a stage's own count.
                if let Some(stage) = file.stages.last_mut() {
                    for word in arguments(rest).into_iter().take(16) {
                        let (name, default) = match word.split_once('=') {
                            None => (word.clone(), ArgDefault::Unset),
                            Some((name, value)) => {
                                let value = value.trim_matches('"');
                                let relative = value.is_empty()
                                    || (value.starts_with('/')
                                        && !value.starts_with("//")
                                        && value.len() <= 256);
                                let default = if relative && !value.contains('$') {
                                    ArgDefault::Relative(value.to_owned())
                                } else {
                                    ArgDefault::Opaque
                                };
                                (name.to_owned(), default)
                            }
                        };
                        if stage.args.len() < 256 && !name.is_empty() && !name.contains('$') {
                            stage.args.push(Arg { name, default, at });
                        }
                    }
                }
            }
            "LABEL" => {
                // `key=value` pairs, or the legacy `LABEL key value`.
                let words = arguments(rest);
                let pairs: Vec<(String, String)> = match words.first() {
                    Some(first) if !first.contains('=') => {
                        vec![(first.clone(), words[1..].join(" "))]
                    }
                    _ => words
                        .iter()
                        .filter_map(|w| w.split_once('='))
                        .map(|(k, v)| (k.to_owned(), v.to_owned()))
                        .collect(),
                };
                for (key, value) in pairs {
                    if key == "org.opencontainers.image.title" {
                        let value = value.trim();
                        if !value.is_empty() && !value.contains('$') {
                            file.stages.last_mut().expect("checked above").title =
                                Some(value.to_owned());
                        }
                    }
                }
            }
            "EXPOSE" | "USER" | "VOLUME" | "SHELL" | "STOPSIGNAL" | "HEALTHCHECK" | "ONBUILD"
            | "MAINTAINER" => {}
            _ => file.unsupported.push(at),
        }
    }
    if let Some(last) = file.stages.last_mut() {
        last.workdir = workdir;
    }
    Ok(file)
}

/// Docker's `.dockerignore` rules: patterns in order, `!` re-includes, `**`
/// spans directories, a leading `/` is dropped. A path is excluded when the
/// last matching rule excludes it (a rule matching a parent excludes children).
pub fn ignored(rules: &[String], path: &[u8]) -> bool {
    ignored_within(rules, path, &mut |_| true).unwrap_or(false)
}

/// [`ignored`], charging each rule an upper bound of its matching work
/// (pattern bytes × path bytes × depth, since every parent prefix is tried);
/// None once `charge` refuses.
pub fn ignored_within(
    rules: &[String],
    path: &[u8],
    charge: &mut dyn FnMut(u64) -> bool,
) -> Option<bool> {
    let depth = path.split(|b| *b == b'/').count() as u64;
    let mut excluded = false;
    for rule in rules {
        let (negated, pattern) = match rule.strip_prefix('!') {
            Some(p) => (true, p),
            None => (false, rule.as_str()),
        };
        let pattern = clean(pattern.trim().trim_start_matches('/').trim_end_matches('/'));
        if pattern.is_empty() {
            continue;
        }
        // A rule matches the path or any of its parents.
        if !charge((pattern.len() as u64 + 1) * (path.len() as u64 + 1) * depth) {
            return None;
        }
        let mut matched = false;
        let mut end = path.len();
        loop {
            if super::packages::glob(pattern.as_bytes(), &path[..end]) {
                matched = true;
                break;
            }
            match path[..end].iter().rposition(|b| *b == b'/') {
                Some(i) => end = i,
                None => break,
            }
        }
        if matched {
            excluded = !negated;
        }
    }
    Some(excluded)
}

/// A `.dockerignore` rule without `.` segments.
fn clean(pattern: &str) -> String {
    pattern
        .split('/')
        .filter(|p| !p.is_empty() && *p != ".")
        .collect::<Vec<_>>()
        .join("/")
}

/// The rules of a `.dockerignore` file.
pub fn ignore_rules(source: &[u8]) -> Vec<String> {
    String::from_utf8_lossy(source)
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#') && l.len() <= 256)
        .take(512)
        .map(str::to_owned)
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const FASTAPI: &str = "FROM oven/bun:1 AS frontend-build\n\nWORKDIR /app\n\nCOPY package.json bun.lock /app/\nCOPY frontend/package.json /app/frontend/\n\nWORKDIR /app/frontend\n\nRUN bun install\n\nCOPY ./frontend /app/frontend\n\nARG VITE_API_URL=\n\nRUN bun run build\n\n\nFROM python:3.14\n\nENV PYTHONUNBUFFERED=1\nCOPY --from=ghcr.io/astral-sh/uv:0.9.26 /uv /uvx /bin/\nWORKDIR /app/\nRUN --mount=type=cache,target=/root/.cache/uv \\\n    --mount=type=bind,source=uv.lock,target=uv.lock \\\n    uv sync --frozen --no-install-workspace --package app\n\nCOPY ./backend/app /app/backend/app\n\nCOPY --from=frontend-build /app/backend/app/frontend /app/backend/app/frontend\nWORKDIR /app/backend/\nCMD [\"fastapi\", \"run\", \"--workers\", \"4\"]\n";

    #[test]
    fn reads_stages_copies_and_opaque_runs() {
        let file = parse(FASTAPI.as_bytes()).unwrap();
        assert_eq!(file.stages.len(), 2);
        let build = &file.stages[0];
        assert_eq!(
            (build.name.as_deref(), build.base.as_str()),
            (Some("frontend-build"), "oven/bun:1")
        );
        assert_eq!(build.runs.len(), 2);
        assert_eq!(
            build.copies[2].destination.as_deref(),
            Some("/app/frontend")
        );
        assert_eq!(&FASTAPI[build.at..build.at + 4], "FROM");
        let last = &file.stages[1];
        assert_eq!(file.built(None), Some(1));
        assert_eq!(file.stage("FRONTEND-BUILD"), Some(0));
        assert_eq!(last.runs.len(), 1, "a continued RUN is one instruction");
        let packaged = last
            .copies
            .iter()
            .find(|c| c.from.as_deref() == Some("frontend-build"))
            .unwrap();
        assert_eq!(
            packaged.destination.as_deref(),
            Some("/app/backend/app/frontend")
        );
        assert!(last
            .copies
            .iter()
            .any(|c| c.from.as_deref() == Some("ghcr.io/astral-sh/uv:0.9.26") && c.into_directory));
    }

    #[test]
    fn interpolation_heredocs_and_escapes_withhold_only_their_claims() {
        let file = parse(b"# escape=`\nFROM alpine AS a\nWORKDIR $HOME\nCOPY x y\nCOPY x /abs\nRUN <<EOF\nCOPY never /parsed\nEOF\nCOPY two `\n  /lines/\nFROM a\n").unwrap();
        let a = &file.stages[0];
        assert_eq!(
            a.copies[0].destination, None,
            "relative to an unknown WORKDIR"
        );
        assert_eq!(a.copies[1].destination.as_deref(), Some("/abs"));
        assert_eq!(a.copies.len(), 3, "the heredoc body is not read");
        assert_eq!(a.copies[2].destination.as_deref(), Some("/lines"));
        assert_eq!(file.stages[1].base, "a");
        assert!(parse(b"\xff\xfe").is_err());
        let many = "FROM a\n".repeat(MAX_STAGES + 1);
        assert!(parse(many.as_bytes()).is_err());
        // An instruction before any FROM (other than ARG) is not understood.
        assert_eq!(parse(b"COPY a b\nFROM x\n").unwrap().unsupported.len(), 1);
    }

    #[test]
    fn a_from_whose_base_names_no_image_starts_no_stage() {
        // MR2: a Rust assignment and a sentence; each is unsupported, and the file
        // builds nothing.
        let file = parse(
            b"let mut from = None;\nfrom = Some(value.to_owned());\nFROM (the start)\nCOPY x y\n",
        )
        .unwrap();
        assert!(file.stages.is_empty(), "{:?}", file.stages);
        assert_eq!(file.unsupported.len(), 4);
        assert_eq!(file.built(None), None);
        // Real references, ARG substitutions and stage names still start stages.
        let file = parse(b"ARG BASE=python:3.14\nFROM ${BASE} AS build\nFROM ghcr.io/org/app@sha256:0123456789abcdef AS runtime\nFROM --platform=linux/arm64 scratch\nFROM build\n").unwrap();
        assert_eq!(
            file.stages
                .iter()
                .map(|s| s.base.as_str())
                .collect::<Vec<_>>(),
            [
                "${BASE}",
                "ghcr.io/org/app@sha256:0123456789abcdef",
                "scratch",
                "build"
            ]
        );
    }

    #[test]
    fn workdirs_are_inherited_from_stages_and_unknown_after_images() {
        let file = parse(b"FROM oven/bun:1 AS base\nWORKDIR /usr/src/app\nFROM base AS install\nCOPY x node_modules\nFROM base AS release\nCOPY --from=install /temp/prod/node_modules node_modules\nFROM oven/bun:1 AS other\nCOPY --from=install /wheels wheels\nWORKDIR /srv\nCOPY y z\n").unwrap();
        let destination =
            |stage: usize, copy: usize| file.stages[stage].copies[copy].destination.clone();
        assert_eq!(
            destination(1, 0).as_deref(),
            Some("/usr/src/app/node_modules")
        );
        assert_eq!(
            destination(2, 0).as_deref(),
            Some("/usr/src/app/node_modules")
        );
        assert_eq!(destination(3, 0), None, "an image's own WORKDIR is unknown");
        assert_eq!(destination(3, 1).as_deref(), Some("/srv/z"));
    }

    #[test]
    fn heredocs_open_only_in_run_copy_and_add_and_stay_linear() {
        let file = parse(b"FROM a AS one\nRUN echo $((1<<2))\nFROM b AS two\nRUN cat <<EOF\nFROM never\nEOF\nCOPY x /y\n").unwrap();
        assert_eq!(file.stages.len(), 2);
        assert_eq!(file.stages[1].copies.len(), 1);
        // One RUN opening 40,000 heredocs: the terminator queue stays linear.
        let mut many = String::from("FROM a\nRUN cat");
        for i in 0..40_000 {
            many.push_str(&format!(" <<E{i}"));
        }
        many.push('\n');
        for i in 0..40_000 {
            many.push_str(&format!("E{i}\n"));
        }
        many.push_str("COPY x /y\n");
        let started = std::time::Instant::now();
        let file = parse(many.as_bytes()).unwrap();
        assert_eq!(
            (file.stages[0].runs.len(), file.stages[0].copies.len()),
            (1, 1)
        );
        assert!(
            started.elapsed() < std::time::Duration::from_secs(5),
            "{:?}",
            started.elapsed()
        );
    }

    #[test]
    fn dockerignore_matching_is_charged() {
        let rules: Vec<String> = (0..512).map(|i| format!("**/x{i}/**")).collect();
        let deep = vec!["d"; 60].join("/");
        let mut units = 0u64;
        assert_eq!(
            ignored_within(&rules, deep.as_bytes(), &mut |u| {
                units += u;
                true
            }),
            Some(false)
        );
        assert!(units > 0);
        assert_eq!(
            ignored_within(&rules, deep.as_bytes(), &mut |_| false),
            None
        );
    }

    #[test]
    fn dockerignore_rules() {
        let rules = ignore_rules(
            b"# comment\n**/__pycache__\nfrontend/dist\nnode_modules\n*.md\n!README.md\n",
        );
        assert!(ignored(&rules, b"backend/app/__pycache__/x.pyc"));
        assert!(ignored(&rules, b"frontend/dist/index.html"));
        assert!(ignored(&rules, b"node_modules/a"));
        assert!(
            !ignored(&rules, b"frontend/node_modules/a"),
            "a root pattern is anchored"
        );
        assert!(ignored(&rules, b"NOTES.md") && !ignored(&rules, b"README.md"));
        assert!(!ignored(&rules, b"backend/app/frontend"));
        assert_eq!(
            absolute("/app/frontend", "../backend/./app/"),
            "/app/backend/app"
        );
    }
}
