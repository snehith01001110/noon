//! AC3: Noon's MCP tools, one table. `tools/list`, the docs' table
//! (`scripts/generate_capabilities.py` reads the names and descriptions
//! here) and the server's answers all come from it.

use serde_json::{json, Value};

/// The server's `instructions`: one paragraph (Claude Code lists it under
/// `## noon` to the first blank line; Codex makes it the namespace's
/// description), at most 300 characters.
pub const INSTRUCTIONS: &str = "Noon runs several coding agents on this repository, each in its own workspace. These tools say who else is working where and whether your changes will collide; they read Noon's index and never change anything. Noon also adds a short note when you touch a file another agent changed.";

pub struct Tool {
    pub name: &'static str,
    pub description: &'static str,
    pub input_schema: fn() -> Value,
}

pub const TOOLS: [Tool; 3] = [
    Tool {
        name: "noon_status",
        description: "Your task and the other tasks on this project: who works where, the files you share with them, and the merge forecast. Call it before planning edits.",
        input_schema: || {
            json!({"type": "object", "properties": {"detail": {"type": "string", "enum": ["concise", "full"]}},
                   "additionalProperties": false})
        },
    },
    Tool {
        name: "noon_file",
        description: "One file: which other tasks changed or last touched it, when, the files near it they changed (imports both ways), and whether a merge is predicted to conflict on it. Call it before editing a file you did not create. With diff, also what they changed in it.",
        input_schema: || {
            json!({"type": "object", "properties": {"path": {"type": "string", "description": "Repository-relative"},
                   "diff": {"type": "boolean", "description": "Also each task's patch, uncommitted edits included"}},
                   "required": ["path"], "additionalProperties": false})
        },
    },
    Tool {
        name: "noon_find",
        description: "Files and systems matching a name or path fragment, with who is working in each. Prefer it over broad greps when you need to know where something lives and who is there.",
        input_schema: || {
            json!({"type": "object", "properties": {"query": {"type": "string"},
                   "limit": {"type": "integer", "minimum": 1, "maximum": 50}},
                   "required": ["query"], "additionalProperties": false})
        },
    },
];

/// Every tool is read-only, safe to repeat and local.
fn annotations() -> Value {
    json!({"readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false})
}

/// `tools/list`'s result.
pub fn list() -> Value {
    json!({"tools": TOOLS.iter().map(|t| json!({
        "name": t.name,
        "description": t.description,
        "inputSchema": (t.input_schema)(),
        "annotations": annotations(),
    })).collect::<Vec<_>>()})
}

pub fn is_tool(name: &str) -> bool {
    TOOLS.iter().any(|t| t.name == name)
}
