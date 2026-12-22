//! AC3: `atlas-runtime mcp`, Noon's stdio MCP server for one task: three
//! read-only tools (`tools::TOOLS`) over the facts. It reads one JSON-RPC
//! message a line (at most 1 MiB; a longer or unreadable line is skipped),
//! answers one request at a time, and never exits on input: each tool call
//! runs on its own thread under `catch_unwind` with a 2 s deadline, a panic
//! or overrun answering "Noon's index is busy". It writes nothing but its
//! replies and, per call, one `asked` packet to the task's events socket.
//! End of input ends it.

use super::facts::Facts;
use super::{text, tools};
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::io::{BufRead, Write};
use std::path::PathBuf;
use std::time::Duration;

/// The protocol versions answered as asked; any other gets the first.
pub const VERSIONS: [&str; 2] = ["2025-06-18", "2025-11-25"];
/// A line past this is skipped.
pub const LINE_BYTES: usize = 1024 * 1024;
/// A tool call answers within this, or says the index is busy.
pub const CALL_DEADLINE: Duration = Duration::from_secs(2);
/// How long a tool's reads wait for a writer.
const READ_WAIT: Duration = Duration::from_secs(1);
pub const BUSY: &str = "Noon's index is busy; try again in a moment.";

/// Which agent the server serves: its events socket's packet format.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Agent {
    Claude,
    Codex,
}

#[derive(Clone, Debug)]
pub struct Server {
    pub data: PathBuf,
    pub project: String,
    pub session: String,
    pub events: Option<PathBuf>,
    pub agent: Agent,
}

/// XP10: tasks `noon_status` names in all, its copies' projects included.
const NAMED: usize = 8;

/// AC4: Claude Code's `--allowedTools` pattern pre-approving Noon's tools.
pub const ALLOWED: &str = "mcp__noon__*";

/// AC4: how an agent starts this server for one task: `{command, args}`.
pub fn declaration(
    data: &std::path::Path,
    project: &str,
    session: &str,
    events: &std::path::Path,
    agent: &str,
) -> Result<Value> {
    let program = std::env::current_exe()?;
    Ok(json!({
        "command": program.to_string_lossy(),
        "args": ["mcp", "--data-dir", data.to_string_lossy(), "--project", project, "--session", session,
                 "--events", events.to_string_lossy(), "--agent", agent],
    }))
}

/// `atlas-runtime mcp --data-dir D --project P --session S [--events SOCK]
/// [--agent claude|codex]`.
pub fn cli() -> Result<()> {
    let mut args = std::env::args().skip(2);
    let (mut data, mut project, mut session, mut events, mut agent) =
        (None, None, None, None, Agent::Claude);
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--data-dir" => data = args.next(),
            "--project" => project = args.next(),
            "--session" => session = args.next(),
            "--events" => events = args.next(),
            "--agent" => {
                agent = match args.next().as_deref() {
                    Some("codex") => Agent::Codex,
                    Some("claude") => Agent::Claude,
                    _ => bail!("--agent is claude or codex"),
                }
            }
            _ => bail!("unknown argument {arg}"),
        }
    }
    let (Some(data), Some(project), Some(session)) = (data, project, session) else {
        bail!("usage: atlas-runtime mcp --data-dir D --project P --session S [--events SOCK] [--agent claude|codex]");
    };
    let server = Server {
        data: PathBuf::from(data),
        project,
        session,
        events: events.map(PathBuf::from),
        agent,
    };
    serve(&server, std::io::stdin().lock(), std::io::stdout().lock())
}

/// Reads requests until end of input, answering each on `output`.
pub fn serve(server: &Server, mut input: impl BufRead, mut output: impl Write) -> Result<()> {
    let mut line = Vec::new();
    loop {
        line.clear();
        let (complete, too_long) = read_line(&mut input, &mut line)?;
        if !complete && line.is_empty() && !too_long {
            return Ok(());
        }
        if too_long {
            continue;
        }
        let Ok(message) = serde_json::from_slice::<Value>(&line) else {
            continue;
        };
        if let Some(reply) = answer(server, &message) {
            let mut bytes = serde_json::to_vec(&reply)?;
            bytes.push(b'\n');
            output.write_all(&bytes)?;
            output.flush()?;
        }
        if !complete {
            return Ok(());
        }
    }
}

/// One line into `line` (without its newline), at most `LINE_BYTES`; a
/// longer one is read to its end and dropped. Returns (ended by a newline,
/// too long).
fn read_line(input: &mut impl BufRead, line: &mut Vec<u8>) -> Result<(bool, bool)> {
    let mut too_long = false;
    loop {
        let buffer = input.fill_buf()?;
        if buffer.is_empty() {
            return Ok((false, too_long));
        }
        let (chunk, ended) = match buffer.iter().position(|b| *b == b'\n') {
            Some(at) => (&buffer[..at], Some(at + 1)),
            None => (buffer, None),
        };
        if !too_long {
            if line.len() + chunk.len() > LINE_BYTES {
                too_long = true;
                line.clear();
            } else {
                line.extend_from_slice(chunk);
            }
        }
        let used = ended.unwrap_or(buffer.len());
        input.consume(used);
        if ended.is_some() {
            return Ok((true, too_long));
        }
    }
}

fn error(id: &Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
}

fn result(id: &Value, result: Value) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "result": result})
}

/// The reply to one message, or none for a notification.
pub fn answer(server: &Server, message: &Value) -> Option<Value> {
    let id = message
        .get("id")
        .filter(|id| id.is_string() || id.is_number())?;
    let Some(method) = message.get("method").and_then(Value::as_str) else {
        return Some(error(id, -32600, "not a request"));
    };
    let params = message.get("params").cloned().unwrap_or(Value::Null);
    Some(match method {
        "initialize" => {
            let asked = params["protocolVersion"].as_str().unwrap_or("");
            let version = VERSIONS
                .iter()
                .find(|v| **v == asked)
                .copied()
                .unwrap_or(VERSIONS[0]);
            result(
                id,
                json!({"protocolVersion": version, "capabilities": {"tools": {}},
                       "serverInfo": {"name": "noon", "version": env!("CARGO_PKG_VERSION")},
                       "instructions": tools::INSTRUCTIONS}),
            )
        }
        "ping" => result(id, json!({})),
        "tools/list" => result(id, tools::list()),
        "tools/call" => result(id, call(server, &params)),
        _ => error(id, -32601, &format!("unknown method {method}")),
    })
}

fn tool_text(text: String, is_error: bool) -> Value {
    json!({"content": [{"type": "text", "text": text}], "isError": is_error})
}

/// What a call's arguments ask, or why they're wrong (the right form shown).
enum Ask {
    Status {
        full: bool,
    },
    /// XP10: `copy` is (project, session) for a path in one of the task's copies.
    File {
        path: String,
        copy: Option<(String, String)>,
        /// MG8: each task's change to it too.
        diff: bool,
    },
    Find {
        query: String,
        limit: usize,
    },
}

fn parse(name: &str, arguments: &Value) -> std::result::Result<Ask, String> {
    let arguments = match arguments {
        Value::Null => &json!({}),
        Value::Object(_) => arguments,
        _ => return Err("arguments are an object".into()),
    };
    let known = |keys: &[&str]| {
        arguments
            .as_object()
            .is_some_and(|o| o.keys().all(|k| keys.contains(&k.as_str())))
    };
    match name {
        "noon_status" => {
            let full = match arguments.get("detail").map(|d| d.as_str()) {
                None | Some(Some("concise")) => false,
                Some(Some("full")) => true,
                _ => {
                    return Err(
                        "noon_status takes {\"detail\": \"concise\" | \"full\"} (optional)".into(),
                    )
                }
            };
            if !known(&["detail"]) {
                return Err(
                    "noon_status takes {\"detail\": \"concise\" | \"full\"} (optional)".into(),
                );
            }
            Ok(Ask::Status { full })
        }
        "noon_file" => {
            let diff = arguments.get("diff").map_or(Some(false), Value::as_bool);
            match (arguments.get("path").and_then(Value::as_str), diff) {
                (Some(path), Some(diff))
                    if known(&["path", "diff"]) && !path.trim().is_empty() =>
                {
                    Ok(Ask::File {
                        path: path.trim().trim_start_matches("./").to_owned(),
                        copy: None,
                        diff,
                    })
                }
                _ => Err("noon_file takes {\"path\": \"<repository-relative path>\", \"diff\": true | false (optional)}".into()),
            }
        }
        "noon_find" => {
            let form = "noon_find takes {\"query\": \"<name or path fragment>\", \"limit\": 1–50 (optional, 10)}";
            let query = arguments
                .get("query")
                .and_then(Value::as_str)
                .filter(|q| !q.trim().is_empty());
            let limit = match arguments.get("limit") {
                None => Some(10),
                Some(limit) => limit
                    .as_u64()
                    .filter(|n| (1..=50).contains(n))
                    .map(|n| n as usize),
            };
            match (query, limit, known(&["query", "limit"])) {
                (Some(query), Some(limit), true) => Ok(Ask::Find {
                    query: query.trim().to_owned(),
                    limit,
                }),
                _ => Err(form.into()),
            }
        }
        _ => Err(format!(
            "unknown tool {name}; Noon's tools are noon_status, noon_file and noon_find"
        )),
    }
}

/// A path as `noon_file` asks it: repository-relative; an absolute one, or one
/// with `..`, made so against the task's workspace (`None` outside it).
/// XP10: or one in one of the task's copies, with that copy's project and id.
type InCopy = Option<(String, String)>;
fn repository_path(server: &Server, path: &str) -> Option<(String, InCopy)> {
    let plain = !path.starts_with('/') && !path.split('/').any(|part| part == "..");
    if plain {
        return Some((path.to_owned(), None));
    }
    let db = crate::database::Database::open_read_only(&server.data.join("atlas.sqlite3")).ok()?;
    let workspace = std::path::PathBuf::from(db.session(&server.session).ok()?.workspace);
    if let Some(own) = super::hooks::relative(&workspace, Some(&workspace), path) {
        return Some((own, None));
    }
    crate::copies::of(&db.0, &server.session)
        .ok()?
        .into_iter()
        .find_map(|copy| {
            let found = super::hooks::relative(std::path::Path::new(&copy.workspace), None, path)?;
            Some((found, Some((copy.project_id, copy.id))))
        })
}

/// A `tools/call`: its result, never an error the client must handle apart.
fn call(server: &Server, params: &Value) -> Value {
    let name = params["name"].as_str().unwrap_or("");
    let mut parsed = parse(name, &params["arguments"]);
    // AC3 review: Claude's tools use absolute paths; one in the task's
    // workspace is asked about as its repository path (never a false
    // all-clear for the raw string), one outside it is refused.
    if let Ok(Ask::File { path, diff, .. }) = &parsed {
        parsed = match repository_path(server, path) {
            Some((path, copy)) => Ok(Ask::File {
                path,
                copy,
                diff: *diff,
            }),
            None => Err("noon_file takes a path inside your workspace: {\"path\": \"<repository-relative path>\"}".into()),
        };
    }
    // Every call of one of Noon's tools is recorded, its path when it has one.
    if tools::is_tool(name) {
        let path = match &parsed {
            Ok(Ask::File { path, .. }) => Some(path.as_str()),
            _ => None,
        };
        asked(server, name, path);
    }
    let ask = match parsed {
        Ok(ask) => ask,
        Err(form) => return tool_text(form, true),
    };
    let (tx, rx) = std::sync::mpsc::channel();
    let worker = server.clone();
    let spawned = std::thread::Builder::new()
        .name("noon-tool".into())
        .spawn(move || {
            let answered =
                std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| run(&worker, ask)));
            let _ = tx.send(answered);
        });
    if spawned.is_err() {
        return tool_text(BUSY.into(), true);
    }
    match rx.recv_timeout(CALL_DEADLINE) {
        Ok(Ok(Ok(text))) => tool_text(text, false),
        Ok(Ok(Err(error))) => {
            // A lasting cause (no such task, an unreadable data folder) says
            // why in the server's log; the agent hears it is busy.
            diag!("noon mcp: {error:#}");
            tool_text(BUSY.into(), true)
        }
        _ => tool_text(BUSY.into(), true),
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_millis() as i64)
}

fn run(server: &Server, ask: Ask) -> Result<String> {
    let started = std::time::Instant::now();
    let facts = Facts::open_waiting(&server.data, &server.project, &server.session, READ_WAIT)?;
    let now = now_ms();
    Ok(match ask {
        Ask::Status { full } => {
            let own = facts.own()?;
            let others = facts.others()?;
            let shared = facts.shared()?;
            let mut answer = text::status(&own, &others, &shared, full, now);
            // PA1: the merges this task's copy predates, each one line.
            let limit = if full {
                text::STATUS_FULL
            } else {
                text::STATUS_CONCISE
            };
            for line in text::merged_status(&facts.merges(&Default::default())?, now) {
                let line = text::one(&line);
                if answer.chars().count() + 2 + line.chars().count() > limit {
                    break;
                }
                answer.push_str("\n\n");
                answer.push_str(&line);
            }
            // XP10: then each copy's project, briefly (its other tasks), naming
            // at most 8 tasks in all; past that, a count.
            let mut named = others
                .tasks
                .iter()
                .filter(|t| t.live)
                .count()
                .min(text::BRIEF_TASKS);
            let db = crate::database::Database::open_read_only(&server.data.join("atlas.sqlite3"))?;
            for copy in crate::copies::of(&db.0, &server.session)?
                .into_iter()
                .take(crate::copies::LIMIT)
            {
                if copy.state != "running" {
                    continue;
                }
                // Past the call's deadline the agent has heard "busy": stop reading.
                if started.elapsed() >= CALL_DEADLINE {
                    break;
                }
                let name: String =
                    db.0.query_row(
                        "SELECT name FROM projects WHERE id=?1",
                        [&copy.project_id],
                        |r| r.get(0),
                    )
                    .unwrap_or_else(|_| "another project".into());
                // A copy's facts that can't be read are said on its own line;
                // the rest of the answer stands (XP10's review).
                let read = Facts::open_waiting(&server.data, &copy.project_id, &copy.id, READ_WAIT)
                    .and_then(|theirs| Ok((theirs.others()?, theirs.shared()?)));
                let (others, shared) = match read {
                    Ok(read) => read,
                    Err(error) => {
                        diag!("noon mcp: copy {}: {error:#}", copy.id);
                        // PA8: one line, whatever the name or path held.
                        answer.push_str("\n\n");
                        answer.push_str(&text::one(&format!(
                            "In your copy of {name} ({}): {}",
                            copy.workspace,
                            text::COPY_UNREADABLE
                        )));
                        continue;
                    }
                };
                let live = others.tasks.iter().filter(|t| t.live).count();
                let line = if live > 0 && named + live.min(text::BRIEF_TASKS) > NAMED {
                    format!(
                        "{live} other {} there.",
                        if live == 1 { "task runs" } else { "tasks run" }
                    )
                } else {
                    named += live.min(text::BRIEF_TASKS);
                    text::brief(&others, &shared, false, now)
                        .map(|b| b.replacen("Noon: ", "", 1))
                        .unwrap_or_else(|| "no other task works there.".into())
                };
                answer.push_str("\n\n");
                answer.push_str(&text::one(&format!(
                    "In your copy of {name} ({}): {line}",
                    copy.workspace
                )));
            }
            answer
        }
        Ask::File {
            path,
            copy: None,
            diff,
        } => {
            let file = facts.file(&path)?;
            let mut answer = text::file(&file, now);
            // PA1: a merge that changed this file after the copy was made.
            if let Some(merged) = facts.merges_of(&path)?.last() {
                let note = text::one(&text::merge_note(merged, &path, now));
                // The note first; the rest of the answer as fits FILE_REPLY.
                let room = text::FILE_REPLY.saturating_sub(note.chars().count() + 2);
                if answer.chars().count() > room {
                    answer = answer
                        .chars()
                        .take(room.saturating_sub(1))
                        .collect::<String>()
                        + "…";
                }
                answer = format!("{note}\n\n{answer}");
            }
            if diff {
                answer = with_patches(answer, &facts, &file, started)?;
            }
            answer
        }
        Ask::File {
            path,
            copy: Some((project, session)),
            diff,
        } => {
            let facts = Facts::open_waiting(&server.data, &project, &session, READ_WAIT)?;
            let file = facts.file(&path)?;
            let answer = text::file(&file, now);
            if diff {
                with_patches(answer, &facts, &file, started)?
            } else {
                answer
            }
        }
        Ask::Find { query, limit } => text::find(&facts.find(&query, limit)?, limit, now),
    })
}

/// MG8: the answer, then what each task changed in the file, read until just before
/// the call's deadline.
fn with_patches(
    answer: String,
    facts: &Facts,
    file: &super::facts::FileFacts,
    started: std::time::Instant,
) -> Result<String> {
    let deadline = started + CALL_DEADLINE - Duration::from_millis(250);
    let (patches, left) = facts.patches(file, deadline)?;
    let patches = text::patches(&file.path, &patches, left);
    Ok(format!("{answer}\n\n{patches}"))
}

/// One `asked` packet to the task's events socket, in its agent's format;
/// nothing on any failure.
fn asked(server: &Server, tool: &str, path: Option<&str>) {
    let Some(events) = &server.events else {
        return;
    };
    let file = path.map(super::facts::encode_path);
    let packet = match server.agent {
        Agent::Claude => {
            json!({"session_id": server.session, "event": "asked", "tool": tool, "actor": "",
                                "call_id": null, "file_id": file})
        }
        Agent::Codex => {
            json!({"owner": server.session, "thread": "", "event": "asked", "tool": tool, "actor": "",
                               "call": null, "turn": null, "root_start": false, "failed": false, "file": file})
        }
    };
    let Ok(bytes) = serde_json::to_vec(&packet) else {
        return;
    };
    if let Ok(socket) = std::os::unix::net::UnixDatagram::unbound() {
        let _ = socket.set_write_timeout(Some(Duration::from_millis(50)));
        let _ = socket.send_to(&bytes, events);
    }
}
