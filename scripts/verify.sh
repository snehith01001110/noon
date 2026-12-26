#!/bin/bash
# The local gate, in tiers (P0.10). See the usage message for all tiers.
#   static   OG4: the static checks alone (generated files, sizes, wording, `cargo fmt`),
#            under a minute: what `scripts/land.sh` runs before a task lands;
#   fast     the static checks and the Rust crate (clippy, tests, debug build):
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
#   ssh-typing  ST9: off-screen terminal measurements on the Mac against a
#               disposable Linux host, beside the Linux release checks.
# The runtime and app tiers need Git 2.54 and Xcode 27: GitHub's `xcode-27` runners
# have them (.github/workflows/runtime.yml, "Release checks"); run them here before merging.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="${HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:${PATH}"
export ATLAS_TEST_TMPDIR="${ATLAS_TEST_TMPDIR:-${PWD}/build/test-fixtures}"
# What Noon gives its own agents, inherited when this runs inside a Noon task: its Git
# observer (which makes the Git suites fail) and its hooks' variables. Never an input.
unset GIT_TRACE2_EVENT GIT_TRACE2_ENV_VARS GIT_TRACE2_PARENT_SID ATLAS_SESSION_ID \
  ATLAS_DATA_DIR ATLAS_PROJECT_ID ATLAS_AGENT_NOTES ATLAS_AGENT_TOOLS
mkdir -p "${ATLAS_TEST_TMPDIR}"
tier="${1:-full}"
case "${tier}" in
  static | fast | runtime | app | full | agents | soak | linux | remote | ssh-typing) ;;
  *) echo "usage: scripts/verify.sh [static|fast|runtime|app|full|agents|soak|linux|remote|ssh-typing]" >&2; exit 2 ;;
esac
runs() { [ "${tier}" = full ] || [ "${tier}" = "$1" ]; }
# Each step's duration, in the log and in build/verify-times.txt (the regression's profile).
mkdir -p build
run_times=$(mktemp "${TMPDIR:-/tmp}/atlas-verify-times.XXXXXX")
# ATLAS_VERIFY_KEEP_GOING=1 is for GitHub's three-core runners, never the release Mac: a
# failed step, or Rust or Swift test (scripts/*_test_again.py), runs once more, a failure
# doesn't stop the app tier, and mac_step's checks are left to the Mac. The run's page
# names all three, and the exit status is 1 when a step failed twice.
failed_steps=()
say() { echo "verify: $*" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}" >&2; }
step() {
  local start=${SECONDS} code=0
  if [ -n "${ATLAS_VERIFY_KEEP_GOING:-}" ] && [ "$(type -t "$1")" != function ]; then
    "$@" || code=$?
    if [ "${code}" != 0 ] && [[ "$*" == *swift_test_again.py* ]]; then
      failed_steps+=("$*")  # its tests had their second run
    elif [ "${code}" != 0 ]; then
      echo "verify: exit ${code}, once more: $*" >&2
      code=0
      "$@" || code=$?
      if [ "${code}" = 0 ]; then say "passed only on a second run: $*"; else failed_steps+=("$*"); fi
    fi
  else
    "$@"
  fi
  echo "verify: $(( SECONDS - start )) s  $([ "${code}" = 0 ] || echo "FAILED (exit ${code}) ")$*" |
    tee -a build/verify-times.txt "${run_times}" >&2
}
# A check of speed, of what a real display shows, or of the app's Linux helpers (zig).
mac_step() {
  if [ -n "${ATLAS_VERIFY_KEEP_GOING:-}" ]; then say "left to the release Mac: $*"; else step "$@"; fi
}
echo "verify ${tier} at $(git rev-parse --short HEAD 2>/dev/null) $(date '+%Y-%m-%d %H:%M:%S')" >> build/verify-times.txt
# A `full` run that passes on a clean checkout is recorded by its tree, with the tools it
# ran with (scripts/verify_fingerprint.sh), in the main checkout's build/verify-passed/:
# scripts/release/verify-run.sh reuses it for a candidate with the identical tree and tools.
# Not when the run was pointed at other binaries or builds (ATLAS_RUNTIME,
# ATLAS_PRIVATE_BUILD, older runtimes, …): only ATLAS_TEST_TMPDIR and ATLAS_SUITE_JOBS
# may be set, which change where and how fast, not what is tested.
record_tree=""
overrides=$(env | sed -n 's/^\(ATLAS_[A-Z0-9_]*\)=.*/\1/p' | grep -vxE 'ATLAS_TEST_TMPDIR|ATLAS_SUITE_JOBS' || true)
# CARGO_TARGET_DIR elsewhere would build there while the suites ran Runtime/target's runtime.
if [ "${tier}" = full ] && [ -z "${overrides}" ] && [ -z "${CARGO_TARGET_DIR:-}" ] &&
  [ -z "$(git status --porcelain 2>/dev/null)" ]; then
  record_tree=$(git rev-parse 'HEAD^{tree}')
fi

# OG4: one list, run by `static` alone and by `fast` (and so `full`).
static_checks() {
  python3 scripts/check_swiftterm_vendor.py
  python3 scripts/generate-notices.py --check
  python3 scripts/check_dependencies.py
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
  python3 scripts/check_user_text.py --self-test
  python3 scripts/check_user_text.py
  python3 scripts/check_plurals.py
  # SP4b: a view reading a sub-model through the store observes it (no forwards).
  python3 scripts/check_store_observers.py
  # 0.4.2's launch freeze: the app's scenes never observe user defaults.
  python3 scripts/check_app_scenes.py
  # OG5: no dialog nested inside an operation (sheets instead).
  python3 scripts/check_modal_calls.py --self-test
  python3 scripts/check_modal_calls.py
  cargo fmt --manifest-path Runtime/Cargo.toml --all --check
  cargo fmt --manifest-path noon-phone/link/Cargo.toml --check
  cargo fmt --manifest-path noon-phone/push/Cargo.toml --check
}

if [ "${tier}" = static ]; then
  step static_checks
fi

swift_test=(swift test)
if [ -n "${ATLAS_VERIFY_KEEP_GOING:-}" ]; then swift_test=(python3 scripts/swift_test_again.py); fi
cargo_test() {
  if [ -n "${ATLAS_VERIFY_KEEP_GOING:-}" ]; then python3 scripts/cargo_test_again.py "$@"; else cargo test "$@"; fi
}

if runs fast; then
  static_checks
  # OG4: scripts/land.sh on disposable repositories.
  bash scripts/test_land.sh
  # The release command and its page, without GitHub, a build or a release.
  python3 scripts/test_release_pipeline.py
  # NL0: the audit of what tasks leave behind, on made-up folders.
  python3 scripts/test_leftover_audit.py
  cargo clippy --locked --manifest-path Runtime/Cargo.toml --workspace --all-targets -- -D warnings
  cargo_test --locked --manifest-path Runtime/Cargo.toml --workspace
  cargo build --locked --manifest-path Runtime/Cargo.toml
  # PH6: the phone's link over iroh, against a relay on this Mac (no internet).
  cargo clippy --locked --manifest-path noon-phone/link/Cargo.toml --all-targets -- -D warnings
  cargo_test --locked --manifest-path noon-phone/link/Cargo.toml
  # PN1: the phone's notifications server, against a stand-in Apple.
  cargo clippy --locked --manifest-path noon-phone/push/Cargo.toml --all-targets -- -D warnings
  cargo_test --locked --manifest-path noon-phone/push/Cargo.toml
  # PH8: pairing v3 end to end (the gateway, local relays, a phone stand-in).
  bash scripts/test_phone_link.sh
  # PH11: deploy/relay/'s configuration with the real iroh-relay and a token.
  bash scripts/test_relay_kit.sh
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
  # The suites in scripts/runtime_suites.txt, several at a time (ATLAS_SUITE_JOBS; the
  # ones measuring latency alone), each one's output in build/suites/<name>.log.
  rm -rf build/suites
  step python3 scripts/run_suites.py
fi

if runs app; then
  # Alone, the tier builds the debug runtime Core and the harnesses start.
  if [ "${tier}" = app ]; then cargo build --locked --manifest-path Runtime/Cargo.toml; fi
  # The harnesses share AtlasCore and SwiftTerm through scripts/harness_modules.sh: build
  # the variants they use side by side while the layout helper builds.
  prebuild_modules() (
    source scripts/harness_modules.sh
    modules=$(mktemp -d "${TMPDIR:-/tmp}/atlas-modules.XXXXXX")
    mkdir "${modules}/debug" "${modules}/release" "${modules}/testing" "${modules}/term"
    harness_module "${modules}/debug" AtlasCore -swift-version 6 &
    harness_module "${modules}/release" AtlasCore -O -swift-version 6 &
    harness_module "${modules}/testing" AtlasCore -O -swift-version 6 -enable-testing &
    harness_module "${modules}/term" SwiftTerm -O -enforce-exclusivity=unchecked -swift-version 5 &
    # A failure here comes back, with its compiler errors, in the harness that needs the module.
    wait || true
    rm -rf "${modules}"
  )
  prebuild_modules > /dev/null 2>&1 &
  modules_pid=$!
  step swift build -c release --package-path Helpers/AtlasLayout
  step swift test --package-path Helpers/AtlasLayout
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" ATLAS_LAYOUT_HELPER="${PWD}/Helpers/AtlasLayout/.build/release/atlas-layout" \
    ATLAS_LAYOUT_ELK="${PWD}/Atlas/Resources/elk/elk.bundled.js" "${swift_test[@]}" --package-path Core ${ATLAS_VERIFY_KEEP_GOING:+--no-parallel}
  wait_modules() { wait "${modules_pid}" || true; }
  step wait_modules
  step env ATLAS_LAYOUT_HELPER="${PWD}/Helpers/AtlasLayout/.build/release/atlas-layout" ATLAS_LAYOUT_ELK="${PWD}/Atlas/Resources/elk/elk.bundled.js" \
    bash scripts/test_layout_helper_fd.sh
  step bash scripts/test_layout_workspace.sh
  step bash scripts/test_scene_canonical.sh
  step python3 scripts/architecture_projection_fixtures.py --check
  step bash scripts/test_architecture_projection.sh
  step bash scripts/test_architecture_map.sh
  step bash scripts/test_file_cards.sh
  step bash scripts/test_modal_hold.sh
  step bash scripts/test_stall_watch.sh
  # PH13: Noon for iPhone through interruptions (relay and gateway restarts, the path
  # moving, two phones on one task, quiet phones and a quiet Mac).
  step bash scripts/test_phone_link.sh --interruptions
  # PH24: ten phones on a bad network for two and a half minutes; a release has an hour
  # of it on GitHub's runners (.github/workflows/runtime.yml, iphone.yml).
  step bash scripts/test_phone_link.sh --soak 150
  # PH16: this phone with Noon 0.6.0's Mac side, and 0.6.0's phone with this one.
  step bash scripts/test_phone_versions.sh
  # The iPhone app's terminal view in a simulator process: scrolling, Hide Keyboard.
  step bash scripts/test_phone_terminal.sh
  # PH22: the iPhone app itself builds.
  step bash scripts/build_phone_app.sh
  # LM11: the whole map's tile layer at 10,000 and 100,000 files: it fails
  # when a case draws nothing or a p95 passes 24 ms, and warns past 8 ms.
  mac_step bash scripts/measure_tile_render.sh > /dev/null
  # MZ12: the whole map's drawing at twelve zooms on the committed fixture (six made-up
  # agents): every gate of ARCHITECTURE.md's "The map at any zoom" held (render_map --check).
  render_out="$(mktemp -d "${TMPDIR:-/tmp}/atlas-render-map.XXXXXX")"
  step bash scripts/render_map.sh --check --agents 6 --out "${render_out}" Core/Tests/AtlasCoreTests/Fixtures/WholeMap/atlas > /dev/null
  rm -rf "${render_out}"
  # PL0: every screen drawn off screen from made-up data (builds a private Debug
  # build in build/PrivateDebug when it's missing or older than the sources).
  screens_out="$(mktemp -d "${TMPDIR:-/tmp}/atlas-render-screens.XXXXXX")"
  step bash scripts/render_screens.sh --check --out "${screens_out}" > /dev/null
  rm -rf "${screens_out}"
  # The store against fixture hosts (SSH, copies, names), linked to the same private
  # Debug build render_screens just made current: run here so it keeps linking.
  mac_step env ATLAS_PRIVATE_BUILD="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}" bash scripts/test_store_hosts.sh > /dev/null
  # KB3: the palette, going back, closed tabs, Zen Mode, New File and Save As (same build).
  step bash scripts/test_window_commands.sh
  # AT3: a task's files, attached, sent, interrupted and refused (same build).
  step bash scripts/test_task_attachments.sh
  # KB4: Go to Definition, its preview, references and the symbol lists (same build).
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_symbol_lookup.sh
  # PV1–PV3: the file tab over the same build: each file's viewer, its switch, links, places kept.
  mac_step env ATLAS_PRIVATE_BUILD="${ATLAS_PRIVATE_BUILD:-${PWD}/build/PrivateDebug}" bash scripts/test_preview_tabs.sh > /dev/null
  # SP0: the terminal path (SP1's bars) and the client's decode (SP2's bar),
  # measured, printed and enforced.
  mac_step bash scripts/measure_terminal_path.sh --enforce > /dev/null
  mac_step bash scripts/measure_client_decode.sh --enforce > /dev/null
  step bash scripts/test_refresh_publications.sh
  step bash scripts/test_session_inspector.sh
  step bash scripts/test_agent_notifications.sh
  mac_step bash scripts/test_file_viewer.sh
  mac_step bash scripts/test_file_previews.sh
  step bash scripts/test_search_reveal.sh
  # TH1: another theme leaves an open file's unsaved text, selection and undo alone.
  step bash scripts/test_theme_change.sh
  step bash scripts/test_workbench.sh
  step bash scripts/test_key_bindings.sh
  # SP3: a divider drag re-runs neither the window nor the panes; the map holds until rest.
  step bash scripts/test_panes.sh
  # SP4a: a tick redraws only the rows whose task changed, not the Tasks list.
  step bash scripts/test_task_rows.sh
  # PL8: Changes' whole-change scroll against its bars (paint, scroll, open).
  mac_step bash scripts/measure_changes.sh > /dev/null
  # PL10: Commit and Merge's runs survive Noon stopping.
  step bash scripts/test_merge_flow_model.sh
  # SP4b: idle ticks don't run the window; a changed snapshot publishes the store once.
  step bash scripts/test_store_idle.sh
  # SP7: one clock for the pulses, paused when nothing pulses, hidden or Reduce Motion.
  mac_step bash scripts/test_pulse_clock.sh > /dev/null
  step bash scripts/test_prompt_editor.sh
  step bash scripts/test_entity_files.sh
  mac_step bash scripts/test_commit_controls.sh
  step bash scripts/test_repository_pane.sh
  # GH1/GH2: the history's pages, a commit tab, and the diff and commit tabs.
  step bash scripts/test_repository_history.sh
  step bash scripts/test_workspace_recovery.sh
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_inspection_coordinator.sh
  # Workspace Cleanup's model: what it lists, Free one or all, a refused Free, Check Again.
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_workspace_cleanup_model.sh
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_file_search_model.sh
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" bash scripts/test_terminal_panel_model.sh
  step env ATLAS_RUNTIME="${PWD}/Runtime/target/debug/atlas-runtime" "${swift_test[@]}" --package-path Terminal
fi

if [ ${#failed_steps[@]} -gt 0 ]; then
  for failure in "${failed_steps[@]}"; do say "FAILED: ${failure}"; done
  exit 1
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

if [ "${tier}" = ssh-typing ]; then
  (
    build_helper=true
    helper_args=()
    for argument in "${@:2}"; do
      case "$argument" in
        --helper|--helper=*|--help|-h|--agree) build_helper=false ;;
      esac
    done
    if "$build_helper"; then
      arch=$(uname -m)
      if [ "$arch" = arm64 ]; then arch=aarch64; fi
      work=$(mktemp -d "${TMPDIR:-/tmp}/noon-typing-helper.XXXXXX")
      trap 'rm -rf "$work"' EXIT
      (unset CONFIGURATION; bash scripts/build-remote-runtime.sh "$work")
      gzip -dc "$work/atlas-runtime-linux-${arch}.gz" > "$work/atlas-runtime"
      test -s "$work/atlas-runtime"
      helper_args=(--helper "$work/atlas-runtime")
    fi
    bash scripts/measure_ssh_typing.sh --only 80ms,80ms-5mbit,200ms-5mbit,80ms-1mbit \
      --json "${PWD}/build/SSH-Typing/measure.json" ${helper_args[@]+"${helper_args[@]}"} "${@:2}"
  )
fi

if [ -n "${record_tree}" ] && [ -z "$(git status --porcelain)" ] && [ "$(git rev-parse 'HEAD^{tree}')" = "${record_tree}" ]; then
  # build/verify-passed/<tree>/: the record, this run's step times and its suites' logs,
  # which verify-run.sh copies into a candidate's folder when it reuses the run.
  passed="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/build/verify-passed"
  mkdir -p "${passed}"
  work=$(mktemp -d "${passed}/.${record_tree}.XXXXXX")
  {
    echo "commit $(git rev-parse HEAD)"
    echo "tree ${record_tree}"
    echo "passed $(date '+%Y-%m-%d %H:%M:%S') in ${SECONDS} s"
    echo "-- tools"
    bash scripts/verify_fingerprint.sh
  } > "${work}/record"
  cp "${run_times}" "${work}/times.txt"
  cp -R build/suites "${work}/suites"
  rm -rf "${passed:?}/${record_tree}"
  mv "${work}" "${passed}/${record_tree}"
  echo "verify: passing full run recorded for tree ${record_tree} (${passed}/${record_tree})"
fi
rm -f "${run_times}"
