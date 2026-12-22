#!/usr/bin/env python3
"""`cargo test` for GitHub's three-core runners, where tests that time something can fail
beside the others: each test that failed runs once more by itself, and the run's page
names those that passed only then. On a Mac scripts/verify.sh runs `cargo test` itself.

Usage: scripts/cargo_test_again.py CARGO_TEST_ARGUMENT…"""
import os
import re
import subprocess
import sys


def run(arguments):
    process = subprocess.Popen(['cargo', 'test', *arguments], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, errors='replace')
    lines = []
    for line in process.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        lines.append(line)
    return process.wait(), ''.join(lines)


def failed(text):
    return sorted(set(re.findall(r'^test (\S+)(?: - should panic)? \.\.\. FAILED$', text, re.M))
                  | set(name for block in re.findall(r'^failures:\n((?:    \S+\n)+)', text, re.M) for name in block.split()))


def main():
    arguments = sys.argv[1:]
    code, text = run([*arguments, '--no-fail-fast'])
    if code == 0:
        return 0
    names = failed(text)
    if not names:  # it didn't build, or a test binary died: nothing to tell apart
        return code
    still = []
    for name in names:
        print(f'cargo_test_again: {name} once more, by itself', flush=True)
        code, text = run([*arguments, '--', '--exact', name, '--test-threads=1'])
        if code != 0 or not re.search(r'^test result: ok\. [1-9]\d* passed', text, re.M):
            still.append(name)
    alone = [name for name in names if name not in still]
    if alone:
        note = f'cargo test: passed only on a second run, by itself: {", ".join(alone)}'
        print(note, flush=True)
        if os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
                summary.write(note + '\n')
    if still:
        print(f'cargo test: FAILED twice: {", ".join(still)}', flush=True)
    return 1 if still else 0


if __name__ == '__main__':
    sys.exit(main())
