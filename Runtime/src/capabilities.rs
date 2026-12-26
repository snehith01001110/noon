//! P1.13a: every capability `hello` lists, in one table.
//! `scripts/generate_capabilities.py` writes the app's `RuntimeCapability`
//! (Core/Sources/AtlasCore/RuntimeCapabilities.swift) from it; `verify.sh
//! fast` checks the two agree.

pub const ALL: &[&str] = &[
    "isolated_workspaces",
    "pty",
    "resize",
    "interrupt",
    "durable_sessions",
    "crash_recovery",
    "workspace_review",
    "project_graph",
    "project_graph_generations",
    "project_graph_configuration",
    "project_graph_declared_roles_v1",
    "project_graph_scope_coverage_v1",
    "activity_stream_v1",
    "claude_activity_v1",
    "git_activity_v1",
    "integration_preflight_v1",
    "integration_merge_v1",
    "merge_news_v1",
    "start_after_v1",
    "workspace_inspection_v1",
    "workspace_reconciliation_v1",
    "workspace_legacy_adoption_v1",
    "workspace_incomplete_annotation_v1",
    "workspace_cleanup_preview_v1",
    "workspace_cleanup_v1",
    "workspace_cleanup_v2",
    "session_delete_v1",
    // WL4: removing a task deletes everything it left (`session.discard`).
    "session_discard_v1",
    "atlas_erase_v1",
    "architecture_map_v1",
    "architecture_settings_v1",
    "architecture_cancel_v1",
    "architecture_runs_v1",
    "tools_check_v1",
    "session_resume_v1",
    "files_v1",
    "files_find_v1",
    "architecture_files_v1",
    "whole_map_v1",
    "whole_map_live_v1",
    "whole_map_live_edges_v1",
    "whole_map_edge_summary_v1",
    "map_communities_v1",
    "map_file_edges_v1",
    "coordination_v1",
    "coordination_forecast_v1",
    "session_footprint_v1",
    "map_symbols_v1",
    "session_symbols_v1",
    "workspace_commit_v1",
    "frames_v2",
    "files_write_v1",
    "files_highlight_v1",
    crate::git_panel::PANEL_CAPABILITY,
    crate::git_panel::OPERATIONS_CAPABILITY,
    crate::git_panel::OPERATIONS_V2_CAPABILITY,
    // GH1: `project.repository.log`, `.commit` and `.commit_diff`.
    crate::repository_history::CAPABILITY,
    crate::task_context::CAPABILITY,
    // AC3: Noon's MCP server for agents (`atlas-runtime mcp`).
    "mcp_v1",
    // SH1: a runtime that outlives its connection (`serve --listen`, `attach`).
    crate::listen::CAPABILITY,
    crate::listen::TERMINAL_LANE,
    // SH1: `shutdown` with `if_idle`; `logs.tail`.
    "shutdown_if_idle_v1",
    "logs_tail_v1",
    // SH4: cosmetic agent names delivered to each computer through the protocol.
    "agent_identities_v1",
    "host_folders_v1",
    "host_remove_data_v1",
    // SH7: `session.output` waits for output (`wait_ms`).
    "output_wait_v1",
    "output_tail_v1",
    "output_next_v1",
    "snapshot_etag_v1",
    // TP0: `runtime.health` (the control loop's queue, turns and commits).
    crate::health::CAPABILITY,
    // FD1–FD2: `project.inspect`, `project.setup` and its operation.
    crate::project_setup::CAPABILITY,
    // XP4: `outside` records and last touches name a file of another imported
    // project with its `place`.
    "activity_places_v1",
    // XP6: `session.start` with `also`; copies' records (`copy_of`).
    "task_copies_v1",
    // PL1: `starts.recent` and the snapshot's `starting`.
    "start_timings_v1",
    // PL5: `session.start` takes `agent_options`.
    "agent_options_v1",
    // SK1: `agent.skills` lists the skills an agent offers a new task.
    "agent_skills_v1",
    // PL7: `session.rename` (the user's name for a task, `user_title`).
    "session_rename_v1",
    // PL8: `session.diff` with `highlight` (syntax spans on the patch).
    "diff_highlights_v1",
    // PL11: `session.git.update` (merge the project's branch into a task's).
    "workspace_update_v1",
    // PL12: `session.branch.push` and `session.branch.status`.
    "branch_push_v1",
    // PL13: freeing merged workspaces automatically (`workspace.auto_free.*`).
    "auto_free_v1",
    // PL3: `project.task_setup.get`/`.set`, `session.setup.retry`/`.skip`, the
    // snapshot's `setup`.
    crate::task_setup::CAPABILITY,
    // FF1: `files.search` (Find in Files).
    crate::search::CAPABILITY,
    // T1: `terminal.*` (the user's own terminals).
    crate::shells::CAPABILITY,
    // TL1: `files.locate`, and `files.read` of the `computer` root.
    crate::locate::CAPABILITY,
    // KB4: `project.symbols.find` and `files.symbols`.
    crate::codegraph::find::CAPABILITY,
    // PV2: `files.bytes` (a file in pieces, for a PDF or a large picture).
    crate::file_bytes::CAPABILITY,
    // AT1: `attachment.put`, and `session.start` with `attachments`.
    crate::attachments::CAPABILITY,
    // AT4: `attachment.put` for a task that has started.
    crate::attachments::later::CAPABILITY,
];
