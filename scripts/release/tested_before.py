#!/usr/bin/env python3
"""Whether a release may take an earlier run's tests on GitHub for its own.

Usage (release.yml, iphone.yml): scripts/release/tested_before.py RUN
The run must have passed "Release checks" (runtime.yml), alone or inside a Release, on
exactly the files being released (the same Git tree, whatever the commit), at most a week
before this release began: GitHub changes its machines' images. scripts/release/pipeline.py names the run; this
asks again on GitHub, so that the page never shows a pass nobody checked. Exits 0 or 1."""
import json
import os
import subprocess
import sys
import time
from datetime import datetime, timezone

DAYS = 7
TESTS, RELEASE = '.github/workflows/runtime.yml', '.github/workflows/release.yml'


def refusal(run, its_tree, tree, repository, jobs, now=None):
    """Why `run`, made on the files `its_tree`, says nothing about `tree`; None when it does.
    `jobs` gives a Release's jobs: one that took its tests from an earlier run has none of
    its own, and its date isn't theirs."""
    path = run['path'].split('@')[0]
    if path not in (TESTS, RELEASE) or (run.get('head_repository') or {}).get('full_name') != repository:
        return 'it is not a run of this repository\'s release tests'
    if (run['status'], run['conclusion']) != ('completed', 'success'):
        return f'it didn\'t pass ({run["conclusion"] or run["status"]})'
    if not tree or its_tree != tree:
        return 'it tested other files'
    age = (now or datetime.now(timezone.utc)) - datetime.fromisoformat(run['created_at'].replace('Z', '+00:00'))
    if age.days >= DAYS:
        return f'it is {age.days} days old'
    if path == RELEASE and not any(job['name'].startswith('Tests / ') and job['conclusion'] == 'success' for job in jobs()):
        return 'it took its tests from another run'
    return None


def ask(path):
    for wait in (5, 15, 30, 60, None):
        reply = subprocess.run(['gh', 'api', path], capture_output=True, text=True)
        if reply.returncode == 0:
            return json.loads(reply.stdout)
        print(f'GitHub did not answer: {reply.stderr.strip()[:200]}', flush=True)
        if wait is None:
            sys.exit(1)
        time.sleep(wait)


def main():
    repository, commit = os.environ['GITHUB_REPOSITORY'], os.environ['GITHUB_SHA']
    if not sys.argv[1].isdigit():
        sys.exit('usage: tested_before.py RUN')
    run = ask(f'repos/{repository}/actions/runs/{sys.argv[1]}')
    trees = [ask(f'repos/{repository}/git/commits/{sha}')['tree']['sha'] for sha in (run['head_sha'], commit)]
    # The age when this release began: a job run again days later isn't refused for that.
    began = datetime.fromisoformat(ask(f'repos/{repository}/actions/runs/{os.environ["GITHUB_RUN_ID"]}')
                                   ['created_at'].replace('Z', '+00:00'))
    why = refusal(run, *trees, repository, lambda: ask(
        f'repos/{repository}/actions/runs/{run["id"]}/jobs?per_page=100')['jobs'], began)
    if why:
        print(f'::error::{run["html_url"]} doesn\'t count for this release: {why}')
        return 1
    said = f'Passed on these very files on {run["created_at"][:10]}: {run["html_url"]}'
    print(said)
    if 'GITHUB_STEP_SUMMARY' in os.environ:
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
            summary.write(said + '\n')
    return 0


if __name__ == '__main__':
    sys.exit(main())
