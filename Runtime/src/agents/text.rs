//! AC2: what Noon says to an agent, in the help's voice: short sentences,
//! agents named as the user sees them, each text bounded. Golden-tested in
//! `agents::tests`.

mod gaps;
mod notes;
mod patches;
pub use notes::*;
pub use patches::patches;

use super::facts::{Arrived, Delta, Depends, Merged, Others, Shared, TaskRef};

/// A brief (session start, resume, compaction) is at most this long.
pub const BRIEF_CHARS: usize = 600;
/// A note (a contested file) is at most this long.
pub const NOTE_CHARS: usize = 240;
/// A prompt's delta is at most this long.
pub const DELTA_CHARS: usize = 400;
/// Live tasks a brief describes.
pub const BRIEF_TASKS: usize = 3;
/// XP10's review: `noon_status`'s line for a copy whose facts can't be read.
pub const COPY_UNREADABLE: &str = "Noon can't read what happens there right now.";

/// PA8: what ends a line for a name (as the app's `isNewline`).
pub fn is_line_break(c: char) -> bool {
    matches!(
        c,
        '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}'
    )
}

/// PA8: characters that are invisible or reorder what an agent reads: controls
/// (C0, C1), zero-width and direction marks, embeddings and isolates, and the tag
/// characters and selectors that would spell out text nobody sees.
fn hidden(c: char) -> bool {
    // A tab is kept: it can't start a line or hide text (a path may hold one).
    c != '\t'
        && (crate::agent_title::invisible(c)
            || matches!(c, '\u{AD}' | '\u{E0000}'..='\u{E007F}' | '\u{E0100}'..='\u{E01EF}'))
}

/// PA8: a name as told: hidden characters become spaces and runs of
/// whitespace one space (`short_title`).
pub fn clean(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let mut space = false;
    for c in line.chars() {
        let c = if hidden(c) { ' ' } else { c };
        if c.is_whitespace() {
            if !space && !out.is_empty() {
                out.push(' ');
            }
            space = true;
        } else {
            out.push(c);
            space = false;
        }
    }
    out.truncate(out.trim_end().len());
    out
}

/// PA8: one line as printed to an agent: hidden characters and line breaks
/// (a path or a system's name can hold them) become spaces; nothing else
/// changes, so an ordinary path is told exactly as it is. A hook's text is one
/// line; a tool's reply is lines each made one before they are joined.
pub fn one(line: &str) -> String {
    line.chars()
        .map(|c| {
            if hidden(c) || is_line_break(c) {
                ' '
            } else {
                c
            }
        })
        .collect()
}

/// "just now", "4 min ago", "2 h ago".
pub fn ago(now: i64, at: i64) -> String {
    let seconds = (now - at).max(0) / 1000;
    if seconds < 60 {
        "just now".into()
    } else if seconds < 3600 {
        format!("{} min ago", seconds / 60)
    } else {
        format!("{} h ago", seconds / 3600)
    }
}

fn plural(n: usize, one: &str, many: &str) -> String {
    format!("{n} {}", if n == 1 { one } else { many })
}

/// "“Rename the parser” (Codex)": a task's one name and its provider.
pub fn who(task: &TaskRef) -> String {
    // "the Codex task started at 10:42" names its provider already.
    if task.provider.is_empty() || task.name.contains(&task.provider) {
        task.name.clone()
    } else {
        format!("{} ({})", task.name, task.provider)
    }
}

/// Joins sentences while they fit in `limit` characters.
fn fit(sentences: impl IntoIterator<Item = String>, limit: usize) -> String {
    let mut out = String::new();
    for sentence in sentences {
        let next = if out.is_empty() {
            sentence.clone()
        } else {
            format!("{out} {sentence}")
        };
        if next.chars().count() > limit {
            break;
        }
        out = next;
    }
    out
}

/// The brief: the other live tasks (three at most), what this task shares
/// with them, and, when Noon's tools are declared, how to ask. `None` when
/// no other task runs. MG9: what each was asked is told of as many of them as
/// leaves every other sentence in.
pub fn brief(others: &Others, shared: &Shared, tools: bool, now: i64) -> Option<String> {
    let goals = others.tasks.iter().filter(|t| t.live);
    let goals = goals.take(BRIEF_TASKS).filter(|t| t.goal.is_some()).count();
    (1..=goals)
        .rev()
        .filter_map(|goals| brief_with(others, shared, tools, now, goals))
        .map(|sentences| sentences.join(" "))
        .find(|brief| brief.chars().count() <= BRIEF_CHARS)
        .or_else(|| Some(fit(brief_with(others, shared, tools, now, 0)?, BRIEF_CHARS)))
}

/// `who`, and what it was asked while `goals` lasts.
fn who_asked(task: &super::facts::OtherTask, goals: &mut usize) -> String {
    match &task.goal {
        Some(goal) if *goals > 0 => {
            *goals -= 1;
            format!("{}, asked {goal}", who(&task.task))
        }
        _ => who(&task.task),
    }
}

fn brief_with(
    others: &Others,
    shared: &Shared,
    tools: bool,
    now: i64,
    mut goals: usize,
) -> Option<Vec<String>> {
    let live: Vec<_> = others.tasks.iter().filter(|t| t.live).collect();
    if live.is_empty() {
        return None;
    }
    let mut sentences = vec![format!(
        "Noon: {} {} on this project{}.",
        plural(live.len(), "other task", "other tasks"),
        if live.len() == 1 { "runs" } else { "run" },
        others
            .behind
            .as_ref()
            .map(|b| format!(" ({b})"))
            .unwrap_or_default()
    )];
    // MP4: early, so that nothing longer takes its room.
    sentences.extend(gaps::gap(
        &shared.gaps,
        false,
        "files shared with you may be missing here",
    ));
    for task in live.iter().take(BRIEF_TASKS) {
        let files = task.files.added + task.files.modified + task.files.deleted;
        let named = who_asked(task, &mut goals);
        let mut sentence = if files == 0 {
            // AF1: "no changes" isn't an all-clear: say it still works, and where.
            match &task.last_touch {
                Some(touch) => format!(
                    "{named}: no changes listed yet, still {} (last {} {} {})",
                    task.state,
                    did(&touch.kind),
                    touch.path,
                    ago(now, touch.at)
                ),
                None => format!("{named}: no changes listed yet, still {}", task.state),
            }
        } else {
            let least = if shared.gaps.has(&task.task.session) {
                "at least "
            } else {
                ""
            };
            let files = plural(files, "file", "files");
            match task.systems.first() {
                Some(system) => format!("{named}: {least}{files} in {}", system.name),
                None => format!("{named}: {least}{files}"),
            }
        };
        if let Some(touch) = task
            .last_touch
            .as_ref()
            .filter(|t| files > 0 && t.kind == "edit")
        {
            sentence.push_str(&format!(" (last edit {})", ago(now, touch.at)));
        }
        sentence.push('.');
        sentences.push(sentence);
    }
    if live.len() > BRIEF_TASKS {
        sentences.push(format!("And {} more.", live.len() - BRIEF_TASKS));
    }
    for with in shared.with.iter().filter(|w| w.paths.count > 0) {
        let paths: Vec<String> = with.paths.top.iter().take(2).cloned().collect();
        sentences.push(format!(
            "You share {} with {}: {}{}.",
            plural(with.paths.count, "file", "files"),
            with.task.name,
            and_more(&paths, with.paths.count),
            if with.forecast.result == "conflicts" {
                " (forecast: conflicts)"
            } else {
                ""
            }
        ));
    }
    if tools {
        sentences.push(
            "Ask noon_status, noon_file or noon_find before editing files others changed.".into(),
        );
    }
    Some(sentences)
}

/// One sentence per change since the agent was last told; `None` when
/// nothing changed.
pub fn delta(delta: &Delta) -> Option<String> {
    let mut sentences = Vec::new();
    // PA7: what an update brought, first.
    if let Some(arrived) = &delta.arrived {
        sentences.push(self::arrived(arrived));
    }
    // PA1: a merge first, the newest last; a merged task isn't also "ended".
    for merged in &delta.merged {
        sentences.push(self::merged(merged));
    }
    for task in &delta.started {
        sentences.push(format!("Noon: {} started.", who(task)));
    }
    for task in &delta.ended {
        if delta.merged.iter().any(|m| m.is(&task.session)) {
            continue;
        }
        sentences.push(format!("Noon: {} ended.", task.name));
    }
    for shared in &delta.shared {
        sentences.push(format!(
            "Noon: you now share {} with {}.",
            shared.path, shared.with.name
        ));
    }
    for task in &delta.conflicts {
        sentences.push(turned(task));
    }
    for depends in &delta.depends {
        sentences.push(self::depends(depends));
    }
    let text = fit(sentences, DELTA_CHARS);
    (!text.is_empty()).then_some(text)
}

/// PA1: at most this many of the merged files are named in one sentence.
const MERGED_NAMED: usize = 3;

/// "2 files you changed (a.py, b.py)": a group of the merged files, naming
/// what is left of `named`.
fn group(paths: &[String], one: &str, many: &str, named: &mut usize) -> Option<String> {
    if paths.is_empty() {
        return None;
    }
    let shown: Vec<&str> = paths.iter().take(*named).map(String::as_str).collect();
    *named -= shown.len();
    let what = if paths.len() == 1 { one } else { many };
    Some(if shown.is_empty() {
        format!("{} {what}", paths.len())
    } else {
        format!("{} {what} ({})", paths.len(), shown.join(", "))
    })
}

/// PA1: a prompt's sentence for a merge this task's copy predates: which of
/// its files the merge touched and how to see the change, said as final and
/// not this task's to change (the research: describe a finished change and
/// who owns it; never present it as another agent's attempt, never ask to
/// merge or rebase). Within `DELTA_CHARS`: the files' names go first.
pub fn merged(merged: &Merged) -> String {
    if !merged.touches() {
        let text = format!("Noon: {}; nothing you changed or import.", merged.event());
        return text.chars().take(DELTA_CHARS).collect();
    }
    let head = format!("Noon: {}.", merged.event());
    let first = merged
        .changed
        .iter()
        .chain(&merged.imports)
        .chain(&merged.imported_by)
        .chain(&merged.looked_at)
        .next()
        .cloned()
        .unwrap_or_default();
    let tail = format!(
        "Your copy still has the old versions; git diff HEAD...{} -- {first} shows the change. \
         It is final: fit your work to it and leave those lines as they are.",
        merged.branch
    );
    for named in [MERGED_NAMED, 1, 0] {
        let mut left = named;
        let parts: Vec<String> = [
            group(
                &merged.changed,
                "file you changed",
                "files you changed",
                &mut left,
            ),
            group(
                &merged.imports,
                "file your changes import",
                "files your changes import",
                &mut left,
            ),
            group(
                &merged.imported_by,
                "file that imports your changes",
                "files that import your changes",
                &mut left,
            ),
            group(
                &merged.looked_at,
                "file you read",
                "files you read",
                &mut left,
            ),
        ]
        .into_iter()
        .flatten()
        .collect();
        let text = format!("{head} It changed {}. {tail}", and_list(&parts));
        if text.chars().count() <= DELTA_CHARS {
            return text;
        }
    }
    // Long names or paths: the command without its path, then cut. Always
    // within `DELTA_CHARS`, or `fit` would drop the merge altogether.
    let text = format!(
        "{head} It changed files your work uses. Your copy still has the old versions; \
         git diff HEAD...{} shows the change. It is final: fit your work to it.",
        merged.branch
    );
    if text.chars().count() <= DELTA_CHARS {
        return text;
    }
    text.chars().take(DELTA_CHARS - 1).collect::<String>() + "…"
}

/// MG5: "a, b, c and 2 more": some of `total`.
fn and_more(shown: &[String], total: usize) -> String {
    match total.saturating_sub(shown.len()) {
        0 => shown.join(", "),
        more => format!("{} and {more} more", shown.join(", ")),
    }
}

/// "a, b and c".
fn and_list(parts: &[String]) -> String {
    match parts {
        [] => String::new(),
        [one] => one.clone(),
        [rest @ .., last] => format!("{} and {last}", rest.join(", ")),
    }
}

/// PA1: `noon_status`'s lines for the merges this task's copy predates.
pub fn merged_status(merges: &[Merged], now: i64) -> Vec<String> {
    merges
        .iter()
        .map(|m| {
            let mut named = MERGED_NAMED;
            let parts: Vec<String> = [
                group(&m.changed, "you changed", "you changed", &mut named),
                group(
                    &m.imports,
                    "your changes import",
                    "your changes import",
                    &mut named,
                ),
                group(
                    &m.imported_by,
                    "import your changes",
                    "import your changes",
                    &mut named,
                ),
                group(&m.looked_at, "you read", "you read", &mut named),
            ]
            .into_iter()
            .flatten()
            .collect();
            let event = match &m.task {
                Some(task) => {
                    format!(
                        "Merged into {} since your copy was made: {}",
                        m.branch, task.name
                    )
                }
                None => format!(
                    "{} gained {} since your copy was made",
                    m.branch,
                    m.gained()
                ),
            };
            format!(
                "{event} ({}), {} {}{}; git diff HEAD...{} shows it.",
                ago(now, m.at),
                m.files,
                if m.files == 1 { "file" } else { "files" },
                if parts.is_empty() {
                    ", none of yours".to_owned()
                } else {
                    format!(": {}", and_list(&parts))
                },
                m.branch
            )
        })
        .collect()
}

/// PA7: the sentence for what the user's update brought into the task's
/// branch (SWE-Shift: an agent acting on what it read before the change
/// fails; so: read them again). Always within `DELTA_CHARS`.
pub fn arrived(arrived: &Arrived) -> String {
    let what = if arrived.files == 1 { "file" } else { "files" };
    let text = format!(
        "Noon: the user merged {} into your branch. {} {what} changed under you ({}{}); read them again before you edit or rely on them. Those changes are final.",
        arrived.branch,
        arrived.files,
        arrived.named.join(", "),
        if arrived.files > arrived.named.len() { ", …" } else { "" }
    );
    if text.chars().count() <= DELTA_CHARS {
        return text;
    }
    let text = format!(
        "Noon: the user merged {} into your branch. {} {what} changed under you; read them again before you edit or rely on them. Those changes are final.",
        arrived.branch, arrived.files
    );
    if text.chars().count() <= DELTA_CHARS {
        return text;
    }
    text.chars().take(DELTA_CHARS - 1).collect::<String>() + "…"
}

/// PA3: a prompt's sentence for a dependency newly true between this task's
/// changes and another task's: a clean merge of text isn't a working one
/// (most clean merges that break, break on a name, signature or data shape).
pub fn depends(depends: &Depends) -> String {
    let verb = match (depends.likely, depends.direction, depends.more) {
        (true, ..) => "may import",
        (false, "imports", more) if more > 0 => "import",
        _ => "imports",
    };
    let mine = match depends.more {
        0 => format!("your {}", depends.mine),
        more => format!("your {} and {more} more of yours", depends.mine),
    };
    if depends.direction == "imports" {
        format!(
            "Noon: {} changed {}, which {mine} {verb}; check it before you rely on it (noon_file {}).",
            depends.with.name, depends.theirs, depends.theirs
        )
    } else {
        format!(
            "Noon: {} changed {}, which {verb} {mine}; your change may affect it (noon_file {}).",
            depends.with.name, depends.theirs, depends.theirs
        )
    }
}

/// PA3: a forecast's result as told: a clean one is a merge of text only.
fn forecast_words(result: &str) -> &str {
    if result == "clean" {
        "no text conflicts"
    } else {
        result
    }
}

/// A prompt's sentence for a pair whose forecast turned to conflicts.
pub fn turned(task: &TaskRef) -> String {
    format!(
        "Noon: the merge forecast with {} turned to conflicts.",
        task.name
    )
}

// AC3: the MCP tools' replies.

use super::facts::{FileFacts, Found, Own};

/// `noon_status` concise is at most this long, `full` at most `STATUS_FULL`.
pub const STATUS_CONCISE: usize = 1_200;
pub const STATUS_FULL: usize = 6_000;
/// `noon_file` is at most this long.
pub const FILE_REPLY: usize = 1_000;
/// `noon_find` is at most this long (AC3 review: 50 long paths with their
/// changers ran to 100 KB).
pub const FIND_REPLY: usize = 4_000;

/// "As of 2 min ago." and why it may be incomplete (`gap`: whose changes are missing,
/// MP4, here since a reply's footer is never cut).
fn footer(now: i64, as_of: i64, behind: Option<&str>, gap: Option<String>) -> String {
    let mut text = format!("As of {}.", ago(now, as_of));
    if let Some(behind) = behind {
        text.push_str(&format!(" {}{}.", behind[..1].to_uppercase(), &behind[1..]));
    }
    if let Some(gap) = gap {
        text.push_str(&format!(" {gap}"));
    }
    text
}

/// Lines while they fit `limit` with the footer; past it, "and N more" and
/// how to ask for them.
fn lines_within(lines: Vec<String>, footer: String, limit: usize, more: &str) -> String {
    let mut out: Vec<String> = Vec::new();
    let mut used = footer.chars().count();
    let total = lines.len();
    let all = length(&lines, &footer) <= limit;
    for (index, line) in lines.into_iter().enumerate() {
        let size = line.chars().count() + 1;
        let tail = format!("and {} more; {more}.", total - index)
            .chars()
            .count()
            + 1;
        if !all && (used + size + tail > limit && index + 1 < total || used + size > limit) {
            out.push(format!("and {} more; {more}.", total - index));
            break;
        }
        used += size;
        out.push(line);
    }
    out.push(footer);
    // PA8: each line is one line, whatever a path or a name in it held.
    out.iter()
        .map(|line| one(line))
        .collect::<Vec<_>>()
        .join("\n")
}

/// What `lines` and the footer come to, joined.
fn length(lines: &[String], footer: &str) -> usize {
    lines.iter().map(|l| l.chars().count() + 1).sum::<usize>() + footer.chars().count()
}

/// `whole` false: there may be more than is listed (MP4).
fn counts(files: &super::facts::FileCounts, whole: bool) -> String {
    let mut parts = Vec::new();
    for (n, what) in [
        (files.modified, "modified"),
        (files.added, "added"),
        (files.deleted, "deleted"),
    ] {
        if n > 0 {
            parts.push(format!("{n} {what}"));
        }
    }
    if parts.is_empty() {
        if whole {
            "no changes".into()
        } else {
            "no changes listed yet".into()
        }
    } else if !whole {
        format!("{}, maybe more", parts.join(", "))
    } else {
        parts.join(", ")
    }
}

/// `noon_status`: this task's changes, the other tasks (each as the brief's
/// line), what this task shares with them and their forecasts, its place in
/// the merge order, then the computer's load (always told) and the merges its copy predates (`after`) as they fit; `full` adds every shared path, delete/modify warnings and
/// ended tasks.
pub fn status(
    own: &Own,
    others: &super::facts::Others,
    shared: &super::facts::Shared,
    load: Option<&str>,
    after: &[String],
    full: bool,
    now: i64,
) -> String {
    let (limit, more) = if full {
        (STATUS_FULL, "the rest was cut")
    } else {
        (STATUS_CONCISE, "ask with detail: \"full\"")
    };
    // MG11: the load's line keeps its place whatever else is cut.
    let whole = limit;
    let limit = limit - load.map_or(0, |l| l.chars().count() + 2);
    // MG9: what as many tasks were asked as leaves every other line in.
    let room: usize = after.iter().map(|l| l.chars().count() + 2).sum();
    let told = |t: &&super::facts::OtherTask| (t.live || full) && t.goal.is_some();
    let goals = others.tasks.iter().filter(told).count();
    let mut text = None;
    for n in (1..=goals).rev() {
        let (mut lines, footer) = status_with(own, others, shared, full, now, n);
        if n < goals {
            lines.push(format!(
                "What {} more were asked didn't fit; {more}.",
                goals - n
            ));
        }
        if length(&lines, &footer) + room <= limit {
            text = Some(lines_within(lines, footer, limit, more));
            break;
        }
    }
    let mut text = text.unwrap_or_else(|| {
        let (lines, footer) = status_with(own, others, shared, full, now, 0);
        lines_within(lines, footer, limit, more)
    });
    for line in load.into_iter().chain(after.iter().map(String::as_str)) {
        let line = one(line);
        if text.chars().count() + 2 + line.chars().count() > whole {
            break;
        }
        text.push_str("\n\n");
        text.push_str(&line);
    }
    text
}

fn status_with(
    own: &Own,
    others: &Others,
    shared: &Shared,
    full: bool,
    now: i64,
    mut goals: usize,
) -> (Vec<String>, String) {
    let mut lines = Vec::new();
    let mut mine = format!("Your task: {}", counts(&own.files, !shared.gaps.own));
    if !own.systems.is_empty() {
        let systems: Vec<String> = own
            .systems
            .iter()
            .map(|s| format!("{} ({})", s.name, s.files))
            .collect();
        mine.push_str(&format!(" in {}", systems.join(", ")));
    }
    mine.push_str(&format!(
        "; forecast into the branch: {}.",
        forecast_words(&shared.target.result)
    ));
    lines.push(mine);
    let live = others.tasks.iter().filter(|t| t.live).count();
    lines.push(format!(
        "{} on this project{}.",
        plural(live, "other task runs", "other tasks run"),
        if others.total > others.tasks.len() {
            format!(" ({} tasks in all)", others.total)
        } else {
            String::new()
        }
    ));
    for task in others.tasks.iter().filter(|t| t.live || full) {
        let mut line = format!(
            "- {} [{}]: {}",
            who_asked(task, &mut goals),
            task.state,
            counts(&task.files, !shared.gaps.has(&task.task.session))
        );
        if let Some(system) = task.systems.first() {
            line.push_str(&format!(" in {}", system.name));
        }
        if let Some(touch) = &task.last_touch {
            line.push_str(&format!(
                "; last {} {} {}",
                touch.kind,
                touch.path,
                ago(now, touch.at)
            ));
        }
        line.push('.');
        lines.push(line);
    }
    for with in &shared.with {
        let shown = if full { with.paths.top.len() } else { 3 };
        let paths: Vec<&str> = with
            .paths
            .top
            .iter()
            .take(shown)
            .map(String::as_str)
            .collect();
        let mut line = format!(
            "You share {} with {}: {}",
            plural(with.paths.count, "file", "files"),
            with.task.name,
            paths.join(", ")
        );
        if with.paths.count > paths.len() {
            line.push_str(&format!(", and {} more", with.paths.count - paths.len()));
        }
        line.push_str(&format!(
            "; forecast: {}",
            forecast_words(&with.forecast.result)
        ));
        if !with.forecast.paths.is_empty() {
            line.push_str(&format!(" in {}", with.forecast.paths.join(", ")));
        }
        if full && with.delete_modify > 0 {
            line.push_str(&format!(
                "; {} deleted by one of you and changed by the other",
                plural(with.delete_modify, "file", "files")
            ));
        }
        line.push('.');
        lines.push(line);
    }
    if let Some(order) = &shared.merge_order {
        let mut line = format!("Merge order: you are {} of {}", order.position, order.of);
        if !order.conflicts_with.is_empty() {
            let after: Vec<String> = order
                .conflicts_with
                .iter()
                .map(|(t, n)| format!("{} ({n})", t.name))
                .collect();
            line.push_str(&format!(", conflicting with {}", after.join(", ")));
        }
        if !order.unranked.is_empty() {
            let names: Vec<String> = order
                .unranked
                .iter()
                .take(2)
                .map(|t| t.name.clone())
                .collect();
            line.push_str(&format!(
                "; not placed: {}",
                and_more(&names, order.unranked.len())
            ));
        }
        line.push('.');
        lines.push(line);
    }
    let as_of = own.as_of.max(others.as_of).max(shared.as_of);
    let behind = own
        .behind
        .as_deref()
        .or(others.behind.as_deref())
        .or(shared.behind.as_deref());
    let gap = gaps::gap(
        &shared.gaps,
        true,
        "shared files and conflicts may be missing here and the merge order may change",
    );
    (lines, footer(now, as_of, behind, gap))
}

/// A touch's kind as a past verb.
fn did(kind: &str) -> &'static str {
    match kind {
        "read" => "read",
        "search" => "searched",
        _ => "edited",
    }
}

/// `noon_file`: who changed or touched one file, the files near it others
/// changed, and predicted conflicts in it; in `limit` characters (`FILE_REPLY`, less what
/// the caller says before it), its footer whole.
pub fn file(facts: &FileFacts, now: i64, limit: usize) -> String {
    let mut lines = Vec::new();
    let edited: Vec<_> = facts
        .edited_by
        .iter()
        .filter(|e| {
            !facts
                .changed_by
                .iter()
                .any(|c| c.task.session == e.task.session)
        })
        .collect();
    if facts.changed_by.is_empty()
        && edited.is_empty()
        && facts.touched_by.is_empty()
        && facts.near.is_empty()
        && facts.conflicts.is_empty()
    {
        // AF1: not an all-clear while others still work.
        lines.push(if facts.gaps.others.is_empty() {
            format!(
                "No other running task changed, touched or depends on {} yet.",
                facts.path
            )
        } else {
            format!(
                "Noon knows of no other running task that changed, touched or depends on {}.",
                facts.path
            )
        });
        if !facts.working.is_empty() {
            let shown: Vec<String> = facts
                .working
                .iter()
                .take(3)
                .map(|w| match &w.last_touch {
                    Some(t) => format!(
                        "{} ({}, last {} {} {})",
                        w.task.name,
                        w.state,
                        did(&t.kind),
                        t.path,
                        ago(now, t.at)
                    ),
                    None => format!("{} ({})", w.task.name, w.state),
                })
                .collect();
            // A line of its own: a long one gives way, never the answer.
            lines.push(format!(
                "{} still running: {}; this can change at any moment.",
                plural(facts.working.len(), "other task is", "other tasks are"),
                and_more(&shown, facts.working.len())
            ));
        }
    }
    for change in &facts.changed_by {
        lines.push(format!(
            "{} {} {} {}.",
            who(&change.task),
            change.status,
            facts.path,
            ago(now, change.observed_at)
        ));
    }
    for edit in edited {
        lines.push(format!(
            "{} edited {} {} (its change list hasn't caught up yet).",
            who(&edit.task),
            facts.path,
            ago(now, edit.at)
        ));
    }
    for touch in &facts.touched_by {
        lines.push(format!(
            "{} last {} it {}.",
            touch.task.name,
            did(&touch.kind),
            ago(now, touch.at)
        ));
    }
    for near in &facts.near {
        let relation = if near.direction == "imports" {
            "It imports"
        } else {
            "It is imported by"
        };
        lines.push(format!(
            "{relation} {}, which {} {}.",
            near.path, near.by.name, near.status
        ));
    }
    for conflict in &facts.conflicts {
        lines.push(format!(
            "A merge with {} is predicted to conflict in it ({}).",
            conflict.with.name,
            conflict.kinds.join(", ")
        ));
    }
    lines_within(
        lines,
        footer(
            now,
            facts.as_of,
            facts.behind.as_deref(),
            gaps::gap(
                &facts.gaps,
                false,
                "a change to this file may be missing here",
            ),
        ),
        limit,
        "the rest was cut",
    )
}

/// `noon_find`: one line per file and system found.
pub fn find(found: &Found, limit: usize, now: i64) -> String {
    let mut lines = Vec::new();
    for file in &found.files {
        let mut line = file.path.clone();
        if let Some(system) = &file.system {
            line.push_str(&format!(" ({system})"));
        }
        if !file.changed_by.is_empty() {
            let names: Vec<&str> = file.changed_by.iter().map(|t| t.name.as_str()).collect();
            line.push_str(&format!(": changed by {}", names.join(", ")));
        }
        lines.push(line);
    }
    for system in &found.systems {
        let mut line = format!("System {}", system.name);
        if !system.changed_by.is_empty() {
            let names: Vec<String> = system
                .changed_by
                .iter()
                .map(|(t, n)| format!("{} ({n} files)", t.name))
                .collect();
            line.push_str(&format!(": changed by {}", names.join(", ")));
        }
        lines.push(line);
    }
    if lines.is_empty() {
        lines.push(format!("Nothing matches “{}”.", found.query));
    } else if found.files.len() >= limit || found.systems.len() >= limit {
        lines.push("There may be more; raise limit.".into());
    }
    lines_within(
        lines,
        footer(
            now,
            found.as_of,
            found.behind.as_deref(),
            gaps::gap(
                &found.gaps,
                false,
                "files and who changed them may be missing here",
            ),
        ),
        FIND_REPLY,
        "raise limit or narrow the query",
    )
}

/// XP10: the brief's lines about the task's copies of other projects: where
/// each is and its original, or that a copy was removed; within the 600
/// characters a brief may take (the rest summed up).
pub fn copies(copies: &[crate::place::CopySpec]) -> Option<String> {
    if copies.is_empty() {
        return None;
    }
    let limit = crate::provider::ADVICE_CHARS;
    let mut text = String::new();
    for (index, copy) in copies.iter().enumerate() {
        let sentence = if copy.removed {
            format!(
                "Noon: your copy of {} was removed; this task no longer works there.",
                copy.name
            )
        } else {
            format!(
                "Noon: you also have your own copy of {} at {} (its original is at {}). Work in the copy: Noon reviews and merges it.",
                copy.name, copy.workspace, copy.folder
            )
        };
        let rest = copies.len() - index;
        // Past the bound, the rest are counted; the agent's environment names them all.
        let what = if rest == 1 { "copy" } else { "copies" };
        let more = if text.is_empty() {
            format!("Noon: you have {rest} {what} of other projects; each one's path is in the ATLAS_TASK_COPIES environment variable.")
        } else {
            format!(" Noon: you also have {rest} more {what} of other projects; each one's path is in the ATLAS_TASK_COPIES environment variable.")
        };
        let room = limit.saturating_sub(more.chars().count());
        let joined = if text.is_empty() {
            sentence.clone()
        } else {
            format!("{text} {sentence}")
        };
        if joined.chars().count() > if rest > 1 { room } else { limit } {
            text.push_str(&more);
            break;
        }
        text = joined;
    }
    (!text.is_empty()).then_some(text)
}
