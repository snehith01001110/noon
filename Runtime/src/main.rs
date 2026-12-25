// `stat` field types differ by OS (macOS `st_dev` is i32, `mode_t` u16):
// conversions needed there are no-ops on Linux (SH0).
#![cfg_attr(
    not(target_os = "macos"),
    allow(clippy::unnecessary_cast, clippy::useless_conversion)
)]
/// One diagnostic line on standard error, which the app keeps as its log
/// (RG3). Unlike `eprintln!` it never panics: when the app is gone, stderr is a
/// closed pipe, and the runtime must still stop its tasks and exit cleanly.
macro_rules! diag {
    ($($arg:tt)*) => {{
        use std::io::Write as _;
        let _ = writeln!(std::io::stderr(), $($arg)*);
    }};
}

#[cfg(target_env = "musl")]
#[global_allocator]
static ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod activity;
mod agent_choice;
mod agent_history;
mod agent_options;
mod agent_title;
// AC1: what Noon tells an agent about the other tasks.
mod agents;
// EN1: the parsers, in their own crate.
use atlas_syntax::{
    go_index, java_index, js_index, python_index, rust_index, rust_loose, swift_index,
    swift_modules, web_resolve,
};
// Analysis worker (SM04); the publication store and methods arrive in SM05.
#[cfg_attr(not(test), allow(dead_code))]
mod architecture;
mod auto_free;
mod background;
mod branch_moves;
mod branch_status;
mod busy;
mod capabilities;
mod code_map;
mod codegraph;
mod codex;
mod conversation;
mod coordination;
mod database;
mod database_check;
mod durability;
mod file_bytes;
mod file_write;
mod files;
mod git_activity;
mod git_ops;
mod git_panel;
mod git_update;
mod git_writing;
mod graph;
mod graph_cache;
mod graph_config;
mod graph_coverage;
mod graph_index;
mod health;
mod highlight;
mod highlight_worker;
mod hook_limit;
mod host;
mod host_remove;
mod ids;
mod inspection;
mod integration;
mod lfs;
mod locate;
mod login_env;
mod machine_load;
mod merge;
mod merge_name;
mod merge_news;
mod messages;
mod output_ring;
mod outside;
mod outside_merge;
mod stop_tree;
mod workspace_discard;
mod workspace_holders;
// XP6: a task's copies of other projects.
mod copies;
// XP4: where a file outside the task's workspace is.
mod patch_spans;
mod place;
// SH0: what differs between macOS and Linux.
mod platform;
mod project_setup;
// SH1: `serve --listen` and `attach`.
mod listen;
mod presence;
mod private_tmp;
mod probe_cache;
mod protocol;
mod provider;
mod pty;
mod repository_history;
mod repository_identity;
mod repository_leftovers;
mod review;
mod review_retry;
mod review_target;
mod save_notes;
mod scratch;
mod search;
mod server;
mod setup_run;
mod shell_reads;
mod shell_writes;
mod shells;
mod skills;
mod supervisor;
mod swift_semantic;
mod task_context;
mod task_scope;
mod task_setup;
mod task_temp;
mod tools;
mod upstream_fetch;
mod workspace;
mod workspace_adoption;
mod workspace_cleanup_files;
pub mod workspace_cleanup_journal;
mod workspace_cleanup_preview;
mod workspace_incomplete;
mod workspace_lifecycle;
mod workspace_loss;
mod workspace_nested;
mod workspace_reconciliation;
mod workspace_strays;
mod workspace_watch;

fn main() {
    // Private state, SQLite sidecars, and terminal output may contain credentials.
    unsafe {
        libc::umask(0o077);
    }
    let result = match std::env::args().nth(1).as_deref() {
        Some("serve") => server::run(),
        Some("remove-host-data") => host_remove::run(),
        // SH1: what ssh runs on a host: relay to (and start) a listening runtime.
        Some("attach") => listen::attach(),
        // SH2: the build this binary is, for a host's installer and probe.
        Some("version") => {
            println!("{}", listen::BUILD);
            Ok(())
        }
        Some("supervise") => supervisor::run(),
        Some("workspace-create") => workspace::create(),
        Some("analyze") => architecture::worker::run(),
        Some("merge-output") => merge::collect_output(),
        Some("codegraph") => codegraph::cli(),
        Some("index") => codegraph::index_main::run(),
        Some("highlight") => highlight_worker::run(),
        Some("facts") => agents::facts::cli(),
        Some("mcp") => agents::mcp::cli(),
        Some("claude-event") => {
            hook_limit::run(provider::forward_hook);
            Ok(())
        }
        Some("codex-event") => {
            hook_limit::run(codex::forward_hook);
            Ok(())
        }
        _ => Err(anyhow::anyhow!(
            "usage: atlas-runtime serve --data-dir PATH [--listen] | attach --data-dir PATH [--start|--no-start] | remove-host-data | version"
        )),
    };
    if let Err(error) = result {
        diag!("atlas-runtime: {error:#}");
        std::process::exit(if error.downcast_ref::<host_remove::Busy>().is_some() {
            75
        } else {
            1
        });
    }
}
