#!/usr/bin/env python3
"""Runs the runtime tier's suites (scripts/runtime_suites.txt) several at a time.

One after another they took 54 of the full regression's 86 minutes (RC17,
November 19), most of it waiting on runtimes, Git and timers rather than CPU.
Each suite already works in its own temporary folders and starts its own
runtime, so they run in parallel; a suite marked `alone:` measures latency or
load and runs by itself after the others, as it always did. A long unittest
suite can be split into shards, and its latency tests taken out to run alone
(read_suites).

Usage: scripts/run_suites.py [--jobs N] [--logs DIR] [--only NAME,...] [--part I/N] [--again] [--without NAME,...] [FILE]

Each suite's output goes to DIR/<name>.log (default build/suites/); a failed
suite's log is printed whole. Every suite runs even after a failure; the exit
status is 1 when any failed. `--part 2/4` runs the second of four parts, which
together are every suite once (GitHub's runners take one each). `--again` runs what
failed once more, by itself (a unittest suite's failed tests, any other suite whole), and
says what passed only then: for GitHub's three-core runners, never the release Mac's
regression. Durations are kept in build/suite-times.json and
the slowest suites start first next time.
"""
import argparse
import json
import re
import os
import shlex
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TIMES = ROOT / 'build' / 'suite-times.json'


def test_names(script):
    """The test methods a unittest script defines, in order (`def test_…` in its source)."""
    return re.findall(r'^\s+def (test_\w+)\(', (ROOT / script).read_text(), re.M)


def read_suites(path):
    """Each line is `[alone:] [shards=N] [alone=test_a,test_b] | command` or just a command.
    `alone:` runs the whole suite by itself after the others; `shards=N` splits a
    unittest script's tests into N runs (`-k`) that take turns in the pool like
    suites; `alone=` takes those tests out to run by themselves after the others."""
    suites = []
    for number, line in enumerate(Path(path).read_text().splitlines(), 1):
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        alone = line.startswith('alone:')
        line = line.removeprefix('alone:').strip()
        options = {}
        if '|' in line.split('python3', 1)[0]:
            head, line = line.split('|', 1)
            options = dict(word.split('=', 1) for word in head.split())
        command = line.strip()
        words = shlex.split(command)
        script = next((w for w in words if w.endswith(('.py', '.sh'))), words[0])
        name = Path(script).stem
        if any(s['name'] == name for s in suites):
            name = f'{name}-{number}'
        shards = int(options.get('shards', 1))
        lonely = [t for t in options.get('alone', '').split(',') if t]
        if shards <= 1 and not lonely:
            suites.append({'name': name, 'command': command, 'base': command, 'alone': alone})
            continue
        tests = test_names(script)
        missing = set(lonely) - set(tests)
        if missing or not tests:
            raise SystemExit(f'{path}:{number}: no test named {", ".join(sorted(missing)) or "test_*"} in {script}')
        rest = [t for t in tests if t not in lonely]

        def run_of(chosen):
            # `*.name` matches the test's full id exactly at its end (fnmatch), not its prefixes.
            return command + ''.join(f" -k '*.{t}'" for t in chosen)
        for index in range(shards):
            chosen = rest[index::shards]
            if chosen:
                suites.append({'name': f'{name}-{index + 1}of{shards}', 'command': run_of(chosen), 'base': command, 'alone': alone})
        if lonely:
            suites.append({'name': f'{name}-alone', 'command': run_of(lonely), 'base': command, 'alone': True})
    return suites


def failed_tests(suite, code, text):
    """The unittest tests that failed, when they account for the whole failure: else
    (a crash, even after the summary; a class that couldn't be set up; an unexpected
    success; not a unittest) nothing."""
    end = re.findall(r'^Ran \d+ tests? in [^\n]*\n+FAILED \(([^)]*)\)\s*$', text, re.M)
    if code != 1 or len(end) != 1 or 'unexpected' in end[0] or not suite['base'].endswith('.py') or not text.rstrip().endswith(f'FAILED ({end[0]})'):
        return []
    counts = dict(part.split('=') for part in end[0].split(', '))
    headers = re.findall(r'^(?:FAIL|ERROR): (.*)$', text, re.M)
    names = [re.match(r'(test_\w+) \(', header) for header in headers]
    if not all(names) or len(headers) != int(counts.get('failures', 0)) + int(counts.get('errors', 0)):
        return []
    return sorted({name[1] for name in names})


def default_jobs():
    # The performance cores: past them the suites' own timers start to slip.
    try:
        cores = int(subprocess.run(['sysctl', '-n', 'hw.perflevel0.physicalcpu'],
                                   capture_output=True, text=True, check=True).stdout)
    except (OSError, ValueError, subprocess.CalledProcessError):
        cores = os.cpu_count() or 4
    return max(2, min(cores, 8))


def part_of(suites, part):
    """The suites of part `I/N`: dealt out in the list's order, those that run alone
    apart, so each part gets its share of both."""
    match = re.fullmatch(r'(\d+)/(\d+)', part)
    index, count = (int(match[1]), int(match[2])) if match else (0, 0)
    if not 1 <= index <= count:
        raise SystemExit(f'--part takes I/N with 1 <= I <= N, not {part}')
    together = [s for s in suites if not s['alone']]
    alone = [s for s in suites if s['alone']]
    return together[index - 1::count] + alone[index - 1::count]


class Runner:
    def __init__(self, logs):
        self.logs = logs
        self.lock = threading.Lock()
        self.running = {}
        self.results = []
        self.stopping = False

    def run(self, suite):
        if self.stopping:
            return
        log = self.logs / f'{suite["name"]}.log'
        start = time.monotonic()
        try:
            with open(log, 'wb') as out:
                process = subprocess.Popen(['bash', '-c', suite['command']], cwd=ROOT, stdout=out,
                                           stderr=subprocess.STDOUT, start_new_session=True)
                with self.lock:
                    self.running[suite['name']] = process
                code = process.wait()
        except Exception as error:  # a suite that couldn't start (EAGAIN, a log it can't write) failed
            code = -1
            try:
                with open(log, 'a') as out:
                    out.write(f'run_suites: could not run it: {error!r}\n')
            except OSError:
                pass
        seconds = time.monotonic() - start
        with self.lock:
            self.running.pop(suite['name'], None)
            self.results.append({'name': suite['name'], 'code': code, 'seconds': round(seconds, 1)})
            word = 'PASS' if code == 0 else f'FAIL (exit {code})'
            print(f'{word:>16}  {seconds:7.1f} s  {suite["name"]}', flush=True)
            if code != 0 and not self.stopping:
                print(f'---- {suite["command"]}', flush=True)
                try:
                    sys.stdout.write(log.read_text(errors='replace'))
                except OSError:
                    pass
                print(f'---- end of {suite["name"]}', flush=True)

    def stop(self, *_):
        self.stopping = True
        with self.lock:
            for process in self.running.values():
                try:
                    os.killpg(process.pid, signal.SIGTERM)
                except ProcessLookupError:
                    pass


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('file', nargs='?', default=str(ROOT / 'scripts' / 'runtime_suites.txt'))
    parser.add_argument('--jobs', type=int, default=int(os.environ.get('ATLAS_SUITE_JOBS') or default_jobs()))
    parser.add_argument('--logs', default=str(ROOT / 'build' / 'suites'))
    parser.add_argument('--only', help='comma-separated suite names')
    parser.add_argument('--without', help='comma-separated suite names left out')
    parser.add_argument('--part', help='I/N: one of N parts that together run every suite once')
    parser.add_argument('--again', action='store_true', help='run each failed suite once more, by itself')
    parser.add_argument('--times', default=str(TIMES), help='durations kept between runs')
    args = parser.parse_args()

    suites = read_suites(args.file)
    if args.only:
        wanted = set(args.only.split(','))
        unknown = wanted - {s['name'] for s in suites}
        if unknown:
            parser.error(f'no suite named {", ".join(sorted(unknown))}')
        suites = [s for s in suites if s['name'] in wanted]
    if args.without:
        left_out = set(args.without.split(','))
        if left_out - {s['name'] for s in suites}:
            parser.error(f'no suite named {", ".join(sorted(left_out - {s["name"] for s in suites}))}')
        suites = [s for s in suites if s['name'] not in left_out]
    if args.part:
        suites = part_of(suites, args.part)
    logs = Path(args.logs)
    logs.mkdir(parents=True, exist_ok=True)
    try:
        times = json.loads(Path(args.times).read_text())
    except (OSError, ValueError):
        times = {}
    # The slowest first, so the last to finish isn't a long one started late.
    together = sorted((s for s in suites if not s['alone']), key=lambda s: -times.get(s['name'], 60))
    alone = [s for s in suites if s['alone']]
    jobs = max(1, args.jobs)
    print(f'run_suites: {len(together)} suites, {jobs} at a time, then {len(alone)} alone; logs in {logs}',
          flush=True)

    runner = Runner(logs)
    signal.signal(signal.SIGTERM, lambda *a: (runner.stop(), sys.exit(143)))
    started = time.monotonic()
    queue = list(together)
    queue_lock = threading.Lock()

    def worker():
        while True:
            with queue_lock:
                if not queue:
                    return
                suite = queue.pop(0)
            runner.run(suite)

    try:
        threads = [threading.Thread(target=worker, daemon=True) for _ in range(min(jobs, len(together)))]
        for thread in threads:
            thread.start()
        for thread in threads:
            while thread.is_alive():
                thread.join(0.5)
        for suite in alone:
            runner.run(suite)
        only_alone = []
        if args.again:
            first = [r['name'] for r in runner.results if r['code'] != 0]
            for suite in [s for s in suites if s['name'] in first]:
                failure = next(r for r in runner.results if r['name'] == suite['name'])
                kept = logs / f'{suite["name"]}.first.log'
                (logs / f'{suite["name"]}.log').replace(kept)
                tests = failed_tests(suite, failure['code'], kept.read_text(errors='replace'))
                if tests:
                    suite = {**suite, 'command': suite['base'] + ''.join(f" -k '*.{t}'" for t in tests)}
                runner.results.remove(failure)
                print(f'run_suites: {suite["name"]} once more, by itself{": " + ", ".join(tests) if tests else ""}', flush=True)
                runner.run(suite)
                if any(r['name'] == suite['name'] and r['code'] == 0 for r in runner.results):
                    only_alone.append(suite['name'] + (f' ({", ".join(tests)})' if tests else ''))
    except KeyboardInterrupt:
        runner.stop()
        print('run_suites: interrupted', flush=True)
        return 130

    for result in runner.results:
        times[result['name']] = result['seconds']
    try:
        Path(args.times).parent.mkdir(parents=True, exist_ok=True)
        Path(args.times).write_text(json.dumps(dict(sorted(times.items())), indent=1) + '\n')
    except OSError:
        pass
    failed = [r['name'] for r in runner.results if r['code'] != 0]
    # A suite with no result never ran (a worker that died): that is a failure too.
    failed += sorted({s['name'] for s in suites} - {r['name'] for r in runner.results})
    total = sum(r['seconds'] for r in runner.results)
    slowest = sorted(runner.results, key=lambda r: -r['seconds'])[:5]
    print(f'run_suites: {len(runner.results)} suites in {time.monotonic() - started:.0f} s '
          f'({total:.0f} s of suite time); slowest: '
          + ', '.join(f'{r["name"]} {r["seconds"]:.0f} s' for r in slowest), flush=True)
    if only_alone:
        note = f'run_suites: passed only on a second run, by itself: {", ".join(only_alone)}'
        print(note, flush=True)
        if os.environ.get('GITHUB_STEP_SUMMARY'):
            with open(os.environ['GITHUB_STEP_SUMMARY'], 'a') as summary:
                summary.write(note + '\n')
    if failed:
        print(f'run_suites: FAILED: {", ".join(failed)}', flush=True)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
