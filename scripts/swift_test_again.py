#!/usr/bin/env python3
"""`swift test` for GitHub's three-core runners, as cargo_test_again.py is for Rust: each
test that failed runs once more by itself, and the run's page names those that passed only
then. On a Mac scripts/verify.sh runs `swift test` itself.

Usage: scripts/swift_test_again.py SWIFT_TEST_ARGUMENT…"""
import os
import re
import subprocess
import sys


def run(arguments):
    process = subprocess.Popen(['swift', 'test', *arguments], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               text=True, errors='replace')
    lines = []
    for line in process.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        lines.append(line)
    return process.wait(), ''.join(lines)


def failed(text):
    """A `--filter` for each test that failed, or None when they don't account for the whole
    failure: a crash, a build, a test with a title for a name. Those are never run again."""
    old = re.findall(r"^Test Case '-\[(\S+) (\S+)\]' failed \(", text, re.M)
    old_issues = len(re.findall(r'^\S.*: error: -\[\S+ \S+\] : ', text, re.M))
    old_total = re.search(r"^Test Suite '(?:All|Selected) tests' (?:passed|failed) at .*\n"
                          r'\s*Executed \d+ tests?, with (?:\d+ tests? skipped and )?(\d+) failures?', text, re.M)
    new = re.findall(r'^\S+ Test (\w+)\([^\n]*\)(?: with \d+ test cases?)? failed after .* with (\d+) issues?', text, re.M)
    new_total = re.search(r'^\S+ Test run with \d+ tests?.* (?:passed after |failed after .* with (\d+) issues?)', text, re.M)
    if (not (old or new) or not old_total or not new_total or re.search(r'unexpected signal|Fatal error', text)
            or int(old_total[1]) != old_issues or bool(old) != bool(old_issues)
            or int(new_total[1] or 0) != sum(int(issues) for _, issues in new)):
        return None
    return sorted({f'^{re.escape(suite)}/{name}$' for suite, name in old} | {rf'[./]{name}\(' for name, _ in new})


def passed(code, text):
    """It ran, and nothing failed: a filter that finds no test exits 0 too."""
    return code == 0 and bool(re.search(r'^\s*Executed [1-9]\d* tests?, with (?:\d+ tests? skipped and )?0 failures', text, re.M)
                              or re.search(r'^\S+ Test run with [1-9]\d* tests?.* passed after ', text, re.M))


def main():
    arguments = sys.argv[1:]
    code, text = run(arguments)
    if code == 0:
        return 0
    filters = failed(text)
    if filters is None:
        print('swift_test_again: more failed than tests with a name; not run again', flush=True)
        return code
    still = []
    for one in filters:
        print(f'swift_test_again: {one} once more, by itself', flush=True)
        if not passed(*run([*arguments, '--filter', one])):
            still.append(one)
    alone = [one for one in filters if one not in still]
    if alone:
        note = f'swift test: passed only on a second run, by itself: {", ".join(alone)}'
        print(note, flush=True)
        if os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
                summary.write(note + '\n')
    if still:
        print(f'swift test: FAILED twice: {", ".join(still)}', flush=True)
    return 1 if still else 0


if __name__ == '__main__':
    sys.exit(main())
