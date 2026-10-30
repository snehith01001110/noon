#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
export ATLAS_TEST_TMPDIR="${ATLAS_TEST_TMPDIR:-${PWD}/build/test-fixtures}"
mkdir -p "${ATLAS_TEST_TMPDIR}"
python3 scripts/check_swiftterm_vendor.py
python3 scripts/generate-notices.py --check
python3 scripts/architecture_vectors.py --check
python3 scripts/check_architecture_oracles.py
cargo fmt --manifest-path Runtime/Cargo.toml --check
cargo clippy --locked --manifest-path Runtime/Cargo.toml --all-targets -- -D warnings
cargo test --locked --manifest-path Runtime/Cargo.toml
cargo build --locked --manifest-path Runtime/Cargo.toml
python3 scripts/test_runtime.py
python3 scripts/measure_load.py --agents 10 --seconds 20 --json "${ATLAS_TEST_TMPDIR}/load-10.json"
python3 scripts/test_terminal_shutdown.py
python3 scripts/test_codex_activity.py
python3 scripts/test_git_activity.py
python3 scripts/test_workspace_watch.py
python3 scripts/test_integration.py
python3 scripts/test_files.py
python3 scripts/test_files_write.py
python3 scripts/test_workspace_commit.py
python3 scripts/test_repository.py
python3 scripts/test_repository_identity.py
python3 scripts/test_operation_lock.py
python3 scripts/test_workspace_ownership.py
python3 scripts/test_workspace_inspection.py
python3 scripts/test_workspace_reconciliation.py
python3 scripts/test_workspace_adoption.py
python3 scripts/test_workspace_incomplete.py
python3 scripts/test_workspace_cleanup_preview.py
python3 scripts/test_inspection_shutdown.py
python3 scripts/test_architecture_worker.py
python3 scripts/test_architecture_protocol.py
python3 scripts/test_architecture_refresh.py
python3 scripts/test_architecture_determinism.py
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
ATLAS_PRE_CONTEXT_RUNTIME="${ATLAS_PRE_CONTEXT_RUNTIME:-${PWD}/build/SM12/atlas-runtime-pre-sm12}" python3 scripts/test_task_context.py
python3 scripts/test_workspace_cleanup_commit.py
python3 scripts/test_workspace_cleanup_full.py
python3 scripts/test_workspace_cleanup_finish.py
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
bash scripts/test_graph_shell.sh
bash scripts/test_session_inspector.sh
bash scripts/test_file_viewer.sh
bash scripts/test_workbench.sh
bash scripts/test_entity_files.sh
bash scripts/test_commit_controls.sh
bash scripts/test_repository_pane.sh
bash scripts/test_workspace_recovery.sh
ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_inspection_coordinator.sh
ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" swift test --package-path Terminal
