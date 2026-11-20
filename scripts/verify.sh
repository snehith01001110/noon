#!/bin/bash
# The local gate, in tiers (P0.10). Usage: scripts/verify.sh [fast|runtime|app|full|agents|soak]
#   fast     static checks and the Rust crate (fmt, clippy, tests, debug build):
#            the hosted CI gate (.github/workflows/fast.yml), on pull requests and by hand;
#   runtime  the runtime's Python suites against the debug runtime;
#   app      the Swift packages, the layout helper and the app harnesses;
#   full     all three in that order (the default): the release regression;
#   agents   AG-R1: real Claude Code and Codex through the runtime, on your own
#            login (a few cents a run), in disposable repositories with private
#            app data; never part of `full`. Transcripts in build/Agents/<run>/;
#   soak     SK1: the release runtime under writing agents and the app's polling
#            (by hand or nightly; never part of `full`): the `realistic` profile
#            (20,000 files, 3 agents, 15 min) is the release gate; `--profile
#            stress` (100,000 files, 8 agents, 30 min) is reported. Report in
#            build/Soak/<run>/.
#   linux    SH0: the runtime as a host runs it (Linux; in a container on a
#            Mac): Rust checks, the suites in scripts/linux/suites.txt, the
#            static host runtime (scripts/linux/run.sh);
#   remote   SH1–SH2: a runtime that outlives its client, and Noon's helper
#            installed and attached through real OpenSSH and a disposable sshd
#            (needs scripts/build-remote-runtime.sh's output; the sshd fixture
#            needs Linux as root, so on a Mac it runs inside the linux tier).
# The runtime and app tiers need Git 2.54 and Xcode 27, which hosted runners
# don't have; run them here before merging.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
export ATLAS_TEST_TMPDIR="${ATLAS_TEST_TMPDIR:-${PWD}/build/test-fixtures}"
mkdir -p "${ATLAS_TEST_TMPDIR}"
tier="${1:-full}"
case "${tier}" in
  fast | runtime | app | full | agents | soak | linux | remote) ;;
  *) echo "usage: scripts/verify.sh [fast|runtime|app|full|agents|soak|linux|remote]" >&2; exit 2 ;;
esac
runs() { [ "${tier}" = full ] || [ "${tier}" = "$1" ]; }

if runs fast; then
  python3 scripts/check_swiftterm_vendor.py
  python3 scripts/generate-notices.py --check
  python3 scripts/architecture_vectors.py --check
  python3 scripts/generate_analyzer_names.py --check
  python3 scripts/generate_capabilities.py --check
  python3 scripts/check_architecture_oracles.py
  # N9: the hot files stop growing (split, then --lower; never raise).
  python3 scripts/check_file_sizes.py
  python3 scripts/check_failure_colours.py
  # PL17: spacing, radii and text sizes under Atlas/Views come from the theme's scale.
  python3 scripts/check_spacing.py
  # PL23: nothing opens a network connection but what the user sends.
  python3 scripts/check_network.py
  # PL16: no internal words in what the window says.
  python3 scripts/check_user_text.py --self-test && python3 scripts/check_user_text.py
  python3 scripts/check_plurals.py
  # SP4b: a view reading a sub-model through the store observes it (no forwards).
  python3 scripts/check_store_observers.py
  # 0.4.2's launch freeze: the app's scenes never observe user defaults.
  python3 scripts/check_app_scenes.py
  cargo fmt --manifest-path Runtime/Cargo.toml --all --check
  cargo clippy --locked --manifest-path Runtime/Cargo.toml --workspace --all-targets -- -D warnings
  cargo test --locked --manifest-path Runtime/Cargo.toml --workspace
  cargo build --locked --manifest-path Runtime/Cargo.toml
  # SH0: build all Linux targets through zig (including the C parts and
  # test executables). cargo-zigbuild is a build command, with no `check`
  # subcommand. Without it the Linux build is skipped with a line.
  if command -v cargo-zigbuild >/dev/null 2>&1; then
    cargo zigbuild --locked --manifest-path Runtime/Cargo.toml --workspace --all-targets \
      --target x86_64-unknown-linux-musl
  else
    echo "verify fast: cargo-zigbuild isn't installed; the Linux check was skipped (SH0)."
  fi
fi

if runs runtime; then
  # Alone, the tier builds the debug runtime its suites start.
  if [ "${tier}" = runtime ]; then cargo build --locked --manifest-path Runtime/Cargo.toml; fi
  python3 scripts/test_runtime.py
  python3 scripts/measure_load.py --agents 10 --seconds 20 --json "${ATLAS_TEST_TMPDIR}/load-10.json"
  python3 scripts/test_terminal_shutdown.py
  python3 scripts/test_codex_activity.py
  python3 scripts/test_git_activity.py
  python3 scripts/test_workspace_watch.py
  python3 scripts/test_last_touch.py
  python3 scripts/test_terminal_busy.py
  python3 scripts/test_integration.py
  python3 scripts/test_files.py
  python3 scripts/test_files_write.py
  python3 scripts/test_workspace_commit.py
  # PL11: Update from the project's branch.
  python3 scripts/test_workspace_update.py
  # PL12: a task's branch pushed under a readable name; where its work stands.
  python3 scripts/test_branch_push.py
  python3 scripts/test_repository.py
  python3 scripts/test_repository_identity.py
  # FD1–FD2: a folder becomes a project (`project.inspect`, `project.setup`).
  python3 scripts/test_project_setup.py
  # XP6–XP8: a task's copies of other projects; PL3: a project's setup for new tasks.
  python3 scripts/test_task_copies.py
  python3 scripts/test_task_setup.py
  # PL5: the agent's model, mode and other options.
  python3 scripts/test_agent_options.py
  python3 scripts/test_operation_lock.py
  python3 scripts/test_workspace_ownership.py
  python3 scripts/test_workspace_inspection.py
  python3 scripts/test_workspace_reconciliation.py
  python3 scripts/test_workspace_adoption.py
  python3 scripts/test_workspace_incomplete.py
  python3 scripts/test_workspace_cleanup_preview.py
  python3 scripts/test_repository_renumbering.py
  python3 scripts/test_inspection_shutdown.py
  python3 scripts/test_architecture_worker.py
  python3 scripts/test_architecture_protocol.py
  python3 scripts/test_architecture_refresh.py
  python3 scripts/test_architecture_determinism.py
  # LM2: the code graph's indexer child.
  python3 scripts/test_codegraph_job.py
  python3 scripts/test_whole_map_protocol.py
  python3 scripts/test_coordination_triggers.py
  python3 scripts/test_codegraph_overlay.py
  python3 scripts/test_coordination.py
  python3 scripts/test_coordination_forecast.py
  # AC1–AC3: the agents' facts, what the hooks tell, Noon's MCP server.
  python3 scripts/test_agent_facts.py
  python3 scripts/test_mcp.py
  # Synthetic oracle cases always; corpus cases need --corpus (see the script's docstring).
  python3 scripts/run_architecture_oracles.py --ticket AM3
  # AM6: every file of the checked-in publications has a drawn home on the
  # whole-repository overview (the fixture built from oracle facts has no folders).
  python3 scripts/measure_map_coverage.py --out build/verify-map-coverage --gate 100 \
    --publications Core/Tests/AtlasCoreTests/Fixtures/Architecture --exclude fastapi-default.full
  python3 scripts/test_preflight_responsiveness.py
  python3 scripts/test_task_scope.py
  python3 scripts/test_task_instructions.py
  python3 scripts/test_runtime_log.py
  # P0.17: builds the pre-SM12 runtime from history (cached in build/) unless
  # ATLAS_PRE_CONTEXT_RUNTIME names one.
  python3 scripts/test_task_context.py
  python3 scripts/test_workspace_cleanup_commit.py
  python3 scripts/test_workspace_cleanup_full.py
  python3 scripts/test_workspace_cleanup_finish.py
  # PL13: merged workspaces freed by themselves, only under every rule.
  python3 scripts/test_auto_free.py
  # PL22: Stop ends what the agent started, never by folder.
  python3 scripts/test_stop_tree.py
  python3 scripts/test_private_tmp.py
  python3 scripts/test_graph.py
  python3 scripts/test_js_graph.py
  python3 scripts/test_web_graph.py
  python3 scripts/test_commonjs_graph.py
  python3 scripts/test_go_graph.py
  python3 scripts/test_rust_graph.py
  python3 scripts/test_python_graph.py
  python3 scripts/test_swift_graph.py
  python3 scripts/test_graph_index.py
  python3 scripts/test_graph_groups.py
  python3 scripts/test_repository_coverage.py
  python3 scripts/test_scope_coverage.py
  # SH1: a runtime that outlives its client; SH7: replies that wait for output.
  python3 scripts/test_host_metadata.py
  python3 scripts/test_host_folders.py
  python3 scripts/test_agent_skills.py
  python3 scripts/test_host_remove_data.py
  python3 scripts/test_listen.py
  python3 scripts/test_output_wait.py
  python3 scripts/test_runtime_health.py
  python3 scripts/test_output_ring.py
fi

if runs app; then
  # Alone, the tier builds the debug runtime Core and the harnesses start.
  if [ "${tier}" = app ]; then cargo build --locked --manifest-path Runtime/Cargo.toml; fi
  swift build -c release --package-path Helpers/AtlasLayout
  swift test --package-path Helpers/AtlasLayout
  ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" ATLAS_LAYOUT_HELPER="${PWD}/Helpers/AtlasLayout/.build/release/atlas-layout" \
    ATLAS_LAYOUT_ELK="${PWD}/Atlas/Resources/elk/elk.bundled.js" swift test --package-path Core
  ATLAS_LAYOUT_HELPER="${PWD}/Helpers/AtlasLayout/.build/release/atlas-layout" ATLAS_LAYOUT_ELK="${PWD}/Atlas/Resources/elk/elk.bundled.js" \
    bash scripts/test_layout_helper_fd.sh
  bash scripts/test_layout_workspace.sh
  bash scripts/test_scene_canonical.sh
  python3 scripts/architecture_projection_fixtures.py --check
  bash scripts/test_architecture_projection.sh
  bash scripts/test_architecture_map.sh
  bash scripts/test_file_cards.sh
  # LM11: the whole map's tile layer at 10,000 and 100,000 files: it fails
  # when a case draws nothing or a p95 passes 24 ms, and warns past 8 ms.
  bash scripts/measure_tile_render.sh > /dev/null
  # MZ12: the whole map's drawing at twelve zooms on the committed fixture (six made-up
  # agents): every gate of docs/MAP_ZOOM_SPRINT.md's rules held (render_map --check).
  render_out="$(mktemp -d "${TMPDIR:-/tmp}/atlas-render-map.XXXXXX")"
  bash scripts/render_map.sh --check --agents 6 --out "${render_out}" Core/Tests/AtlasCoreTests/Fixtures/WholeMap/atlas > /dev/null
  rm -rf "${render_out}"
  # PL0: every screen drawn off screen from made-up data (builds a private Debug
  # build in build/PrivateDebug when it's missing or older than the sources).
  screens_out="$(mktemp -d "${TMPDIR:-/tmp}/atlas-render-screens.XXXXXX")"
  bash scripts/render_screens.sh --check --out "${screens_out}" > /dev/null
  rm -rf "${screens_out}"
  # The store against fixture hosts (SSH, copies, names), linked to the same private
  # Debug build render_screens just made current: run here so it keeps linking.
  ATLAS_PRIVATE_BUILD="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}" bash scripts/test_store_hosts.sh > /dev/null
  # SP0: the terminal path (SP1's bars) and the client's decode (SP2's bar),
  # measured, printed and enforced.
  bash scripts/measure_terminal_path.sh --enforce > /dev/null
  bash scripts/measure_client_decode.sh --enforce > /dev/null
  bash scripts/test_graph_shell.sh
  bash scripts/test_session_inspector.sh
  bash scripts/test_agent_notifications.sh
  bash scripts/test_file_viewer.sh
  bash scripts/test_workbench.sh
  # SP3: a divider drag re-runs neither the window nor the panes; the map holds until rest.
  bash scripts/test_panes.sh
  # SP4a: a tick redraws only the rows whose task changed, not the Tasks list.
  bash scripts/test_task_rows.sh
  # PL8: Changes' whole-change scroll against its bars (paint, scroll, open).
  bash scripts/measure_changes.sh > /dev/null
  # PL10: Commit and Merge's runs survive Noon stopping.
  bash scripts/test_merge_flow_model.sh
  # SP4b: idle ticks don't run the window; a changed snapshot publishes the store once.
  bash scripts/test_store_idle.sh
  # SP7: one clock for the pulses, paused when nothing pulses, hidden or Reduce Motion.
  bash scripts/test_pulse_clock.sh > /dev/null
  bash scripts/test_prompt_editor.sh
  bash scripts/test_entity_files.sh
  bash scripts/test_commit_controls.sh
  bash scripts/test_repository_pane.sh
  bash scripts/test_workspace_recovery.sh
  ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_inspection_coordinator.sh
  ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" swift test --package-path Terminal
fi

# Opt-in only: it runs real agents on the user's account.
if [ "${tier}" = agents ]; then
  cargo build --locked --manifest-path Runtime/Cargo.toml
  export PATH="${HOME}/.local/bin:${PATH}"
  ATLAS_REAL_AGENTS=1 python3 scripts/test_real_agents.py -v
fi

# Opt-in only: the release runtime under load (15 minutes for the realistic profile).
if [ "${tier}" = soak ]; then
  cargo build --locked --release --manifest-path Runtime/Cargo.toml
  ATLAS_RUNTIME="${PWD}/Runtime/target/release/atlas-runtime" python3 scripts/soak.py "${@:2}"
fi

if [ "${tier}" = linux ]; then
  scripts/linux/run.sh
fi

if [ "${tier}" = remote ]; then
  cargo build --locked --manifest-path Runtime/Cargo.toml
  python3 scripts/test_listen.py
  python3 scripts/test_remote_host.py
fi
