#!/usr/bin/env python3
"""Whether a Codex release changed the hooks, titles or plugin code Atlas relies on.

Atlas observes Codex through hooks (Runtime/src/codex.rs) and accepts any
Codex from 0.160.0 whose hooks feature is stable, so a new Codex keeps its
structured activity without an Atlas update. Run this when Codex ships a
release. It compares the upstream files that define what Atlas reads (hook
payloads, configuration, trust, how hook commands run, thread titles and the
local plugin that supplies Noon's tools) between the reviewed and new releases.

    check_codex_hooks_upstream.py [--diff] [TAG]

TAG defaults to the latest GitHub release (for example `rust-v0.163.0`).
Exit 0: none of those files changed; record TAG as REVIEWED. Exit 1: list of
changed files (with `--diff`, their diffs) to review against codex.rs before
recording it. Exit 2: GitHub couldn't be read. Reads public GitHub data only;
set GITHUB_TOKEN to raise the unauthenticated rate limit."""
import argparse
import difflib
import json
import os
import sys
import urllib.error
import urllib.request

REPOSITORY = 'openai/codex'
# The last release whose hook files were reviewed against codex.rs. 0.160.0's
# payloads were checked first; 0.162.1 changed only how matchers are compiled,
# with the same result for Atlas's match-all hooks; 0.169.0 (November 19) made
# local tool hooks' `cwd` the command's own directory (already relied on), added
# model-request and environment hooks and plugin content trust: nothing else Atlas
# reads changed (build/CodexUpstream/review.md). 0.180.0 adds optional hook
# fields and policies. The seven command hooks still work and its temporary
# title request disables plugins separately from its MCP server overrides.
REVIEWED = 'rust-v0.180.0'
FILES = [
    # What a hook receives on stdin, and the events Atlas registers.
    'codex-rs/hooks/src/schema.rs',
    'codex-rs/hooks/src/types.rs',
    'codex-rs/hooks/src/events/common.rs',
    'codex-rs/hooks/src/events/session_start.rs',
    'codex-rs/hooks/src/events/user_prompt_submit.rs',
    'codex-rs/hooks/src/events/pre_tool_use.rs',
    'codex-rs/hooks/src/events/permission_request.rs',
    'codex-rs/hooks/src/events/post_tool_use.rs',
    'codex-rs/hooks/src/events/stop.rs',
    'codex-rs/hooks/src/events/interrupt.rs',
    'codex-rs/core/src/hook_runtime.rs',
    # How `-c hooks.<Event>=[...]` is read, matched and keyed for trust.
    'codex-rs/hooks/src/declarations.rs',
    'codex-rs/hooks/src/config_rules.rs',
    'codex-rs/hooks/src/engine/discovery.rs',
    'codex-rs/hooks/src/engine/matcher.rs',
    'codex-rs/hooks/src/engine/dispatcher.rs',
    # How a hook command runs, and which variables reach it (Atlas passes the
    # task's endpoint, owner, workspace and, from AG-R4a, its own runtime in
    # ATLAS_CODEX_* variables; the command expands ATLAS_CODEX_HOOK, so the
    # shell hooks run with matters, and `$CODEX_HOME/.env` can set variables).
    'codex-rs/hooks/src/registry.rs',
    'codex-rs/hooks/src/engine/command_runner.rs',
    'codex-rs/protocol/src/shell_environment.rs',
    'codex-rs/core/src/session/mod.rs',
    'codex-rs/core/src/shell.rs',
    'codex-rs/arg0/src/lib.rs',
    # PL6: the temporary, tool-free thread, its overrides and the terminal
    # title that replaces the first prompt on the interactive thread.
    'codex-rs/tui/src/app/thread_title.rs',
    'codex-rs/tui/src/temporary_structured_request.rs',
    'codex-rs/tui/src/config_update.rs',
    'codex-rs/tui/src/chatwidget/status_surfaces.rs',
    'codex-rs/tui/src/terminal_title.rs',
    'codex-rs/app-server/src/config_manager.rs',
    'codex-rs/config/src/overrides.rs',
    # AC4: plugin enablement, the active local installation and .mcp.json.
    'codex-rs/config/src/types.rs',
    'codex-rs/core-plugin-common/src/installed.rs',
    'codex-rs/plugin-materialization/src/store.rs',
    'codex-rs/core-plugins/src/loader.rs',
]


def fetch(url, raw=False):
    request = urllib.request.Request(url, headers={'User-Agent': 'atlas-codex-hooks-check'})
    if not raw:
        request.add_header('Accept', 'application/vnd.github+json')
    if os.environ.get('GITHUB_TOKEN'):
        request.add_header('Authorization', 'Bearer ' + os.environ['GITHUB_TOKEN'])
    with urllib.request.urlopen(request, timeout=30) as response:
        data = response.read()
    return data.decode() if raw else json.loads(data)


def blobs(tag):
    tree = fetch(f'https://api.github.com/repos/{REPOSITORY}/git/trees/{tag}?recursive=1')
    if tree.get('truncated'):
        raise RuntimeError(f'the file list for {tag} was truncated')
    return {entry['path']: entry['sha'] for entry in tree['tree'] if entry['type'] == 'blob'}


def source(tag, path):
    try:
        return fetch(f'https://raw.githubusercontent.com/{REPOSITORY}/{tag}/{path}', raw=True)
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return ''
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument('tag', nargs='?', help='the release tag to check (default: the latest release)')
    parser.add_argument('--diff', action='store_true', help='print the changed files\' diffs')
    options = parser.parse_args()
    try:
        tag = options.tag or fetch(f'https://api.github.com/repos/{REPOSITORY}/releases/latest')['tag_name']
        reviewed = blobs(REVIEWED)
        new = reviewed if tag == REVIEWED else blobs(tag)
    except (urllib.error.URLError, RuntimeError, KeyError, ValueError) as error:
        print(f'Couldn’t read {REPOSITORY} from GitHub: {error}', file=sys.stderr)
        return 2
    changed = [path for path in FILES if path not in new or reviewed.get(path) != new[path]]
    if tag == REVIEWED and not changed:
        print(f'{tag}: all {len(FILES)} watched source files are present in the reviewed release.')
        return 0
    print(f'{REVIEWED} → {tag}: {len(FILES) - len(changed)} of {len(FILES)} files Atlas relies on are unchanged.')
    if not changed:
        print(f'Nothing to review. Record {tag} as REVIEWED in this script.')
        return 0
    for path in changed:
        state = 'removed' if path not in new else 'added' if path not in reviewed else 'changed'
        print(f'  {state}: {path}')
    print(f'Review: https://github.com/{REPOSITORY}/compare/{REVIEWED}...{tag}')
    if options.diff:
        for path in changed:
            try:
                before, after = source(REVIEWED, path), source(tag, path)
            except urllib.error.URLError as error:
                print(f'Couldn’t read {path}: {error}', file=sys.stderr)
                return 2
            sys.stdout.writelines(difflib.unified_diff(
                before.splitlines(True), after.splitlines(True),
                f'{REVIEWED}/{path}', f'{tag}/{path}'))
    print('Check changes against Runtime/src/codex.rs, codex/plugin.rs and agent_title.rs. '
          'Run check_codex_hooks_installed.py before recording the tag as REVIEWED.')
    return 1


if __name__ == '__main__':
    sys.exit(main())
