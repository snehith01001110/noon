#!/usr/bin/env python3
"""TP0: a keystroke's echo over SSH, in the conditions the terminal sprint
fixes: a slow disk (every commit of the helper's loop made `--commit-delay`
ms slower, as a network home folder's fsync), noisy agents (`--noisy N`
stand-in tasks redrawing or writing files, each polled as the app polls a
terminal), and a whole-map read running meanwhile (`--behind-map`). Each
scenario reports echo p50/p95/max and the helper's `runtime.health` (queue
waits, turns, commits) for that scenario alone.

The helper is a Linux build with debug assertions (`--commit-delay` needs
them) and optimized as the shipped one, made by
`CARGO_PROFILE_REMOTE_DEV_DEBUG_ASSERTIONS=true cargo zigbuild --profile
remote-dev --target aarch64-unknown-linux-musl` (or `--binary`), in a
private sshd container (scripts/ssh_container_fixture.py) behind the
calibrated delay pipeline SH7 uses. No real host, account, key or agent.

    python3 scripts/measure_remote_echo.py --json build/TP0/remote.json \\
        --netem 40 --commit-delay 100 --noisy 4 --behind-map
"""
import argparse
import base64
import json
import os
import platform
import subprocess
import threading
import time
import uuid
from pathlib import Path

from measure_remote_latency import RemoteRPC, known_key, prepare, read_map, stats, timed, wait_map
from ssh_container_fixture import ContainerSSHFixture
from test_remote_host import Host

ROOT = Path(__file__).resolve().parents[1]
HELPER = '/home/noon/tp0-runtime'
# Stand-in agents: a terminal interface that redraws (as Claude Code and Codex
# do while working), and one that writes a file in its workspace (watcher
# edits, each a record on the helper's loop).
REDRAW = "while :; do printf '\\033[H\\033[2J'; i=0; while [ $i -lt 30 ]; do printf 'working %s %s\\n' $i $(date +%N); i=$((i+1)); done; sleep 0.03; done"
WRITER = "i=0; while :; do i=$((i+1)); echo $i > noisy-$i.txt; printf 'wrote %s\\n' $i; sleep 0.1; done"


def install_binary(fixture, binary):
    fixture.run('exec', '-i', fixture.name, 'python3', '-c',
                f"import os,sys,pwd; p='{HELPER}'; open(p,'wb').write(sys.stdin.buffer.read()); os.chmod(p,0o700); "
                "u=pwd.getpwnam('noon'); os.chown(p,u.pw_uid,u.pw_gid)",
                input=binary.read_bytes(), capture_output=True)


def attach(host, data, delay_ms):
    environment = f'ATLAS_TEST_COMMIT_DELAY_MS={delay_ms} ' if delay_ms else ''
    return RemoteRPC(subprocess.Popen(
        [*host.base(), '--', host.fixture.host, f'{environment}{HELPER} attach --data-dir {data} --start'],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE))


def start_task(client, project, command, title):
    identity = str(uuid.uuid4())
    client.call('session.start', {'id': identity, 'project_id': project, 'title': title, 'provider': 'Shell',
                                  'program': '/bin/sh', 'args': ['-c', command]}, timeout=60)
    return identity


class Background:
    """What the app does meanwhile: a held output poll per noisy terminal,
    the snapshot every second, and (`--behind-map`) whole-map reads."""

    def __init__(self, client):
        self.client = client
        self.stop = threading.Event()
        self.threads = []
        self.errors = []
        self.counts = {'pages': 0, 'snapshots': 0, 'map_reads': 0}

    def run(self, name, loop):
        def body():
            try:
                while not self.stop.is_set():
                    loop()
            except Exception as error:  # reported, never hidden
                if not self.stop.is_set():
                    self.errors.append(f'{name}: {error!r}')
        thread = threading.Thread(target=body, daemon=True)
        thread.start()
        self.threads.append(thread)

    def poll(self, identity):
        after = [0]

        def loop():
            page = self.client.call('session.output', {'id': identity, 'after': after[0], 'wait_ms': 2000})
            if page['chunks']:
                after[0] = page['chunks'][-1]['seq']
            self.counts['pages'] += 1
        self.run(f'poll {identity[:8]}', loop)

    def snapshots(self):
        def loop():
            self.client.call('snapshot')
            self.counts['snapshots'] += 1
            self.stop.wait(1)
        self.run('snapshot', loop)

    def maps(self, project, header, files):
        def loop():
            read_map(self.client, project, header, files)
            self.counts['map_reads'] += 1
        self.run('map', loop)

    def close(self):
        self.stop.set()
        for thread in self.threads:
            thread.join(10)


def echo(client, project, characters, samples=None):
    """As SH7's echo, through `wait_ms`, one character at a time."""
    identity = start_task(client, project, 'stty -echo -icanon; printf fixture-ready; cat', 'echo fixture demo')
    after = 0
    try:
        ready = ''
        while 'fixture-ready' not in ready:
            page = client.call('session.output', {'id': identity, 'after': after, 'wait_ms': 2000})
            for chunk in page['chunks']:
                ready += base64.b64decode(chunk['data']).decode(errors='replace')
                after = chunk['seq']
        samples = [] if samples is None else samples
        for index in range(characters):
            char = bytes([97 + index % 26])
            output = client.submit('session.output', {'id': identity, 'after': after, 'wait_ms': 2000})
            start = time.monotonic()
            sent = client.submit('session.input', {'id': identity, 'data': base64.b64encode(char).decode()})
            text = b''
            # As the app: a wait that ends empty is asked again (a busy helper
            # can take longer than one wait to store the echo).
            while not text:
                page = output.result(30)
                text = b''.join(base64.b64decode(c['data']) for c in page['chunks'])
                if page['chunks']:
                    after = page['chunks'][-1]['seq']
                elif time.monotonic() - start > 30:
                    raise RuntimeError('No echo within 30 s')
                else:
                    output = client.submit('session.output', {'id': identity, 'after': after, 'wait_ms': 2000})
            if text != char:
                raise RuntimeError(f'Echo lost or reordered: {text!r} != {char!r}')
            samples.append((time.monotonic() - start) * 1000)
            sent.result(30)
        return stats(samples)
    finally:
        try:
            client.call('session.stop', {'id': identity})
        except (OSError, EOFError, RuntimeError, TimeoutError):
            pass  # a collapsed helper: the scenario says so


def scenario(host, args, name, delay_ms, noisy, behind_map):
    data = f'/home/noon/.noon/tp0-{name}'
    client = attach(host, data, delay_ms)
    # A helper whose queue is full stops reading requests, and a write to it
    # then blocks: past the limit the scenario is recorded as collapsed.
    watchdog = threading.Timer(args.scenario_timeout, client.process.kill)
    watchdog.start()
    samples = []
    try:
        return measure(client, args, name, delay_ms, noisy, behind_map, samples)
    except (OSError, EOFError, RuntimeError, TimeoutError) as error:
        if watchdog.is_alive():
            raise
        stop_helpers(host.fixture)
        result = {'scenario': name, 'commit_delay_ms': delay_ms, 'noisy': noisy, 'behind_map': behind_map,
                  'collapsed': True, 'echoes_before_collapse': len(samples),
                  'echo_ms_before_collapse': stats(samples) if samples else None,
                  'reason': f'{args.characters} echoes not done within {args.scenario_timeout:.0f} s ({error!r})'}
        print(json.dumps(result), flush=True)
        return result
    finally:
        watchdog.cancel()
        client.close()


def stop_helpers(fixture):
    """After a collapse: the helper outlives its connection (`attach --start`),
    so it and its stand-in tasks would load every later scenario. Ends them
    all in the container (nothing else there runs this helper or these loops)."""
    # Bracketed so the patterns never match the shell running them.
    helper = f'[{HELPER[0]}]{HELPER[1:]}'
    fixture.exec('sh', '-c', f"pkill -KILL -f '{helper}' || true; "
                 "pkill -KILL -f 'printf .workin[g] |noisy[-]\\$i|fixture[-]ready' || true")
    # A killed process can still be exiting: look again for up to a second.
    for _ in range(10):
        remaining = fixture.exec('sh', '-c', f"pgrep -f '{helper}' || true").stdout.strip()
        if not remaining:
            break
        time.sleep(0.1)
    if remaining:
        raise RuntimeError(f'Helper processes survived a collapse: {remaining!r}')


def measure(client, args, name, delay_ms, noisy, behind_map, samples):
    background = None
    try:
        hello = client.call('hello', timeout=60)
        if 'runtime_health_v1' not in hello['capabilities']:
            raise RuntimeError('This helper has no runtime.health (build it from this checkout)')
        project = client.call('project.add', {'path': '/home/noon/repo'})['id']
        header = map_project = None
        if behind_map:
            map_project = client.call('project.add', {'path': '/home/noon/map-repo'})['id']
            header = wait_map(client, map_project)
            while client.call('project.map.files', {'id': map_project})['status'] != 'complete':
                time.sleep(.2)
        background = Background(client)
        tasks = [start_task(client, project, REDRAW if index % 2 == 0 else WRITER, f'noisy fixture demo {index}')
                 for index in range(noisy)]
        for identity in tasks:
            background.poll(identity)
        background.snapshots()
        if behind_map:
            background.maps(map_project, header, args.map_files)
        time.sleep(2 if tasks or behind_map else .5)
        client.call('runtime.health', {'reset': True})
        result = {'scenario': name, 'commit_delay_ms': delay_ms, 'noisy': noisy, 'behind_map': behind_map,
                  'echo_ms': echo(client, project, args.characters, samples)}
        result['health'] = client.call('runtime.health')
        result['background'] = dict(background.counts)
        background.close()
        result['background_errors'] = background.errors
        for identity in tasks:
            client.call('session.stop', {'id': identity})
        client.call('shutdown')
        print(json.dumps({k: result[k] for k in ('scenario', 'echo_ms')} | {
            'commits': result['health']['commits'], 'request_queue_p95_ms': result['health']['request_queue']['p95_ms']}), flush=True)
        return result
    finally:
        if background:
            background.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--json', type=Path, required=True)
    parser.add_argument('--netem', type=int, default=40, help='target one-way ms (40 → 80 ms RTT)')
    parser.add_argument('--commit-delay', type=int, default=0, help='ms added to each commit of the helper loop')
    parser.add_argument('--noisy', type=int, default=0, help='stand-in agents printing meanwhile')
    parser.add_argument('--behind-map', action='store_true', help='also type while whole-map reads run')
    parser.add_argument('--characters', type=int, default=100)
    parser.add_argument('--map-files', type=int, default=20000)
    parser.add_argument('--only', help='comma-separated scenarios: fast, slow-disk, noisy, slow-disk-noisy, behind-map')
    parser.add_argument('--scenario-timeout', type=float, default=300)
    parser.add_argument('--binary', type=Path, help='Linux helper (default: Runtime/target/<arch>-unknown-linux-musl/remote-dev)')
    args = parser.parse_args()
    machine = {'arm64': 'aarch64'}.get(platform.machine(), platform.machine())
    binary = args.binary or ROOT / f'Runtime/target/{machine}-unknown-linux-musl/remote-dev/atlas-runtime'
    if not binary.is_file():
        parser.error(f'Build the Linux helper with debug assertions first (see --help): {binary}')
    scenarios = [('fast', 0, 0, False)]
    if args.commit_delay:
        scenarios.append(('slow-disk', args.commit_delay, 0, False))
    if args.noisy:
        scenarios.append(('noisy', 0, args.noisy, False))
        if args.commit_delay:
            scenarios.append(('slow-disk-noisy', args.commit_delay, args.noisy, False))
    if args.behind_map:
        scenarios.append(('behind-map', 0, 0, True))
    if args.only:
        wanted = set(args.only.split(','))
        scenarios = [entry for entry in scenarios if entry[0] in wanted]
    args.json.parent.mkdir(parents=True, exist_ok=True)
    report = {'fixture': 'private Linux sshd; calibrated delay pipeline (SH7)', 'binary': str(binary),
              'characters': args.characters, 'target_rtt_ms': 2 * args.netem, 'scenarios': []}
    with ContainerSSHFixture(network_proxy=True) as fixture:
        known_key(fixture)
        prepare(fixture, files=1, map_files=args.map_files if args.behind_map else 0)
        install_binary(fixture, binary)
        # The delay applies to connections opened after it is set (as SH7):
        # the fixture's own round trip first, then a new connection to calibrate.
        pilot = Host(fixture)
        pilot.open()
        try:
            probe = attach(pilot, '/home/noon/.noon/tp0-probe', 0)
            try:
                probe.call('hello', timeout=60)
                baseline = stats([timed(lambda: probe.call('hello'))[0] for _ in range(30)])
                probe.call('shutdown')
            finally:
                probe.close()
        finally:
            pilot.close()
        fixture.proxy.delay = max(.001, (2 * args.netem - baseline['p50']) / 2000)
        host = Host(fixture)
        host.open()
        try:
            probe = attach(host, '/home/noon/.noon/tp0-probe', 0)
            try:
                probe.call('hello', timeout=60)
                for _ in range(4):
                    sample = stats([timed(lambda: probe.call('hello'))[0] for _ in range(12)])
                    difference = 2 * args.netem - sample['p50']
                    if abs(difference) <= 2:
                        break
                    fixture.proxy.delay = max(.001, fixture.proxy.delay + difference / 2000)
                report['fixture_baseline_rtt_ms'] = baseline
                report['actual_rtt_ms'] = stats([timed(lambda: probe.call('hello'))[0] for _ in range(20)])
                report['data_folder'] = probe.call('runtime.health')['data_folder']
                probe.call('shutdown')
            finally:
                probe.close()
            for name, delay_ms, noisy, behind_map in scenarios:
                report['scenarios'].append(scenario(host, args, name, delay_ms, noisy, behind_map))
                args.json.write_text(json.dumps(report, indent=2) + '\n')
        finally:
            host.close()
    args.json.write_text(json.dumps(report, indent=2) + '\n')
    print(f'Report: {args.json}')


if __name__ == '__main__':
    main()
