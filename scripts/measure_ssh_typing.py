#!/usr/bin/env python3
"""ST1 (#199): typing in a task's terminal on a computer reached over SSH, against
the bars of the SSH typing sprint (#163). Run it as scripts/measure_ssh_typing.sh,
which builds the Swift side (the app's own client and terminals) and passes its
arguments here.

Each row is one link and one host: a private Linux container (a made-up account
and key) behind a relay that delays, limits and stalls the connection
(scripts/ssh_network_proxy.py), with the Linux helper built from this checkout,
four stand-in agents redrawing (two at 20 KiB/s, two at 100 KiB/s), fifteen
shells at a prompt and one more task whose terminal is typed in: twenty running
tasks, the most the helper runs. For each row it prints the echo of 8 keys a
second for 30 s through the app's client beside plain `ssh -tt` typing the same
keys over the same link, what resizing and reopening a terminal took, the bytes
a second each request kind put on the channel, and the helper's `runtime.health`.

    scripts/measure_ssh_typing.sh --json build/ST1/run-1.json
    scripts/measure_ssh_typing.sh --only 80ms,80ms-1mbit --keys 80
    scripts/measure_ssh_typing.sh --agree build/ST1/run-1.json build/ST1/run-2.json

Helpers: `cargo zigbuild --locked --profile remote --manifest-path
Runtime/Cargo.toml --target <arch>-unknown-linux-musl` (the shipped build), and
for the slow-disk row the same with `--profile remote-dev`,
`CARGO_PROFILE_REMOTE_DEV_DEBUG_ASSERTIONS=true` and
`CARGO_TARGET_DIR=Runtime/target/assert` (the test-only commit delay needs debug
assertions). The old-helper row takes the helper out of a published Noon ZIP
(`--old-app`).

`--host ALIAS` measures a computer of your own instead, as your `ssh` reaches it
without a prompt: one row, no relay (the link is what it is), judged only against
plain ssh. It runs a helper of its own beside Noon's (another data folder, so
Noon's tasks there are not touched) with the same twenty made-up tasks, in one
new folder in the account's home; at the end it stops them and removes the folder.
`--helper` must be a build for that computer's processor.

What the relay can't show: it ends TCP on both sides, so the link's own loss
recovery and congestion control aren't there (`stall` gives a recovery's shape),
and the two computers' buffers hold more ahead of a byte than a real link's
(about 2 MiB; `ssh beside a download` measures it). Noon asks for output a page at
a time, so what waits ahead of an echo is what Noon asked for, wherever it waits.

Exit status: 0 every bar met, 1 a bar missed, 2 a row couldn't be measured.
No application launch, real agent or system alert.
"""
import argparse
import gzip
import json
import math
import os
import platform
import shlex
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import uuid
import zipfile
from pathlib import Path

from measure_remote_latency import RemoteRPC, known_key
from ssh_container_fixture import ContainerSSHFixture, Unavailable

ROOT = Path(__file__).resolve().parents[1]
READY = 'fixture-ready'
# Echo p95 and max (ms) for each link of the sprint: (round trip ms, kbit/s; 0 is no limit).
BARS = {(80, 0): (130, 300), (80, 5000): (150, 400), (200, 5000): (280, 600), (80, 1000): (200, 600)}
OVER_SSH = 60  # also missed when p95 is this many ms over plain ssh's
AGENT_RATES = [20 * 1024, 20 * 1024, 100 * 1024, 100 * 1024]
IDLE = 15

# The stand-in agent: a screen redrawn at a steady number of bytes a second, each
# frame naming the terminal's size (so a resize's redraw can be told from the ones
# before it). At 100 KiB/s a frame is longer than the screen and scrolls, as a
# build's output does. Once a second it rewrites a file in its workspace, as an agent
# at work edits: the helper records it and the task's Changes show it. Its lines are
# made-up words, paths, numbers and colours, new in each frame, so that ssh's
# compression finds about what it finds in an agent's own output.
AGENT = r'''#!/usr/bin/env python3
import fcntl, os, random, signal, struct, sys, termios, time
rate = int(sys.argv[1])
frames = 10 if rate <= 30000 else 20
resized = [False]
pick = random.Random(int(sys.argv[2]))  # each agent its own text
words = ('reading writing checking the a of to in for with when before after file function result value test build error warning '
         'passed failed update remove change request reply cursor window buffer session project branch commit merge index queue '
         'because should could would every other first last next return option string number list map set key').split()
def phrase():
    kind = pick.random()
    if kind < .2: return 'src/%s/%s_%s.rs:%d' % (pick.choice(words), pick.choice(words), pick.choice(words), pick.randrange(1, 2000))
    if kind < .35: return '%d.%02d ms' % (pick.randrange(900), pick.randrange(100))
    if kind < .45: return '%08x' % pick.getrandbits(32)
    return ' '.join(pick.choice(words) for _ in range(pick.randrange(2, 7)))
signal.signal(signal.SIGWINCH, lambda *_: resized.__setitem__(0, True))
def size():
    try: rows, cols = struct.unpack('hhhh', fcntl.ioctl(1, termios.TIOCGWINSZ, b'\0' * 8))[:2]
    except OSError: rows, cols = 0, 0
    return rows or 24, cols or 80
start, count = time.monotonic(), 0
while True:
    rows, cols = size()
    want = rate // frames
    frame = ('\x1b[H\x1b[2J\x1b[1mworking\x1b[0m frame %d size %dx%d \r\n' % (count, rows, cols)).encode()
    width, step = max(20, min(cols, 120) - 1), 0
    while True:
        text = '%4d ' % step
        while len(text) < width: text += phrase() + ' '
        cut = pick.randrange(5, 20)
        line = (text[:cut] + '\x1b[38;5;%dm' % pick.randrange(16, 256) + text[cut:width] + '\x1b[0m\r\n').encode()
        if len(frame) + len(line) > want: break
        frame += line; step += 1
    frame += b'.' * (want - len(frame))
    while frame: frame = frame[os.write(1, frame):]
    count += 1
    if count % frames == 0:
        with open('demo-edit.txt', 'w') as edited: edited.write('made-up work, second %d\n' % (count // frames))
    while not resized[0] and time.monotonic() < start + count / frames: time.sleep(.005)
    if resized[0]:
        # Drawn again at once for the new size, as an agent does; the pace goes on from here.
        resized[0] = False; start = time.monotonic() - count / frames
'''


def stats(values):
    ordered = sorted(values)
    if not ordered:
        return {'n': 0}
    return {'n': len(ordered), 'p50': round(statistics.median(ordered), 3),
            'p95': round(ordered[math.ceil(.95 * len(ordered)) - 1], 3), 'max': round(ordered[-1], 3)}


def until(moment):
    """Sleeps to `moment` on the monotonic clock, the last milliseconds awake: a sleep alone overruns by several."""
    remaining = moment - time.monotonic()
    if remaining > .004: time.sleep(remaining - .004)
    while time.monotonic() < moment: pass


class Row:
    def __init__(self, name, rtt, kbit, gate=False, compression=False, commit_delay=0, stall=None, archived=0,
                 processes=0, helper='current', what=''):
        self.name, self.rtt, self.kbit, self.gate = name, rtt, kbit, gate
        self.compression, self.commit_delay, self.stall = compression, commit_delay, stall
        self.archived, self.processes, self.helper, self.what = archived, processes, helper, what

    @property
    def link(self):
        return f'{self.rtt} ms' + (f', {self.kbit / 1000:g} Mbit/s' if self.kbit else ', no limit')


ROWS = [
    Row('80ms', 80, 0, gate=True),
    Row('80ms-5mbit', 80, 5000, gate=True),
    Row('200ms-5mbit', 200, 5000, gate=True),
    Row('80ms-1mbit', 80, 1000, gate=True),
    Row('archived', 80, 5000, archived=100, what='100 archived tasks in the snapshot'),
    Row('slow-disk', 80, 5000, commit_delay=20, helper='assert', what="each commit of the helper's loop 20 ms slower"),
    Row('stall', 80, 5000, stall=(300, 5), what='nothing delivered for 300 ms every 5 s'),
    Row('compression', 80, 5000, compression=True, what='ssh Compression=yes'),
    Row('compression-1mbit', 80, 1000, compression=True, what='ssh Compression=yes'),
    Row('old-helper', 80, 5000, helper='old', what="the helper of Noon 0.4.3"),
    Row('processes', 80, 5000, processes=3000, what="3,000 more processes of the account"),
]
# Diagnostic rows, selected explicitly.
EXTRA = [
    Row('slow-disk-0', 80, 5000, helper='assert', what="the slow-disk row's helper, no delay"),
    Row('200ms-unlimited', 200, 0, what='high round trip without a bandwidth limit'),
]


class Target:
    """The computer measured, reached with `ssh`: the private container, or a host the user named."""

    def __init__(self, alias, local, config=None, scratch='.noon/st1', proxy=None):
        self.alias, self.local, self.config, self.scratch, self.proxy = alias, Path(local), config, scratch, proxy
        self.socket = self.local / 'setup.sock'
        self.master = None
        self.home = None

    def ssh(self, *options):
        return ['/usr/bin/ssh', *(['-F', str(self.config)] if self.config else []), '-o', 'BatchMode=yes',
                '-o', 'ForwardAgent=no', '-o', 'ClearAllForwardings=yes', '-o', 'LogLevel=ERROR', *options]

    def open(self):
        """One connection for the setup's commands (never the measured one)."""
        self.master = subprocess.Popen([*self.ssh('-N', '-M', '-S', str(self.socket), '-o', 'ControlMaster=yes',
                                                  '-o', 'ControlPersist=no', '-o', 'ConnectTimeout=20'), '--', self.alias],
                                       stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            if subprocess.run([*self.ssh('-S', str(self.socket), '-O', 'check'), '--', self.alias], capture_output=True).returncode == 0:
                self.home = self.run('printf %s "$HOME"').stdout.decode()
                return
            if self.master.poll() is not None:
                raise RuntimeError('ssh could not connect: ' + self.master.stderr.read().decode(errors='replace').strip())
            time.sleep(.1)
        raise RuntimeError('ssh did not connect within 30 s')

    def close(self):
        if self.master and self.master.poll() is None:
            subprocess.run([*self.ssh('-S', str(self.socket), '-O', 'exit'), '--', self.alias], capture_output=True)
            try: self.master.wait(5)
            except subprocess.TimeoutExpired: self.master.terminate(); self.master.wait(5)
        if self.master: self.master.stderr.close()
        self.master = None

    def channel(self, script, *options):
        return [*self.ssh('-S', str(self.socket), '-o', 'ControlMaster=no', *options), '--', self.alias, 'sh -c ' + shlex.quote(script)]

    def run(self, script, input=None, timeout=300, check=True):
        result = subprocess.run(self.channel(script, '-T'), input=input, capture_output=True, timeout=timeout)
        if check and result.returncode:
            raise RuntimeError(f'On {self.alias}: {script[:80]!r} failed: {result.stderr.decode(errors="replace").strip()[:300]}')
        return result

    def path(self, name):
        return f'"$HOME"/{shlex.quote(self.scratch + "/" + name)}'

    def attach(self, commit_delay=0):
        """What the measured channel runs, and the setup's own before it."""
        environment = f'export ATLAS_TEST_COMMIT_DELAY_MS={commit_delay}; ' if commit_delay else ''
        return f'{environment}exec {self.path("atlas-runtime")} attach --data-dir {self.path("data")} --start'


def prepare(target, helper):
    """The scratch folder: the helper, the stand-in agent and a repository of one file."""
    target.run(f'umask 077; mkdir -p "$HOME"/{shlex.quote(target.scratch)} && test ! -e {target.path("data")}')
    target.run(f'umask 077; cat > {target.path("atlas-runtime")} && chmod 700 {target.path("atlas-runtime")}', input=helper.read_bytes())
    target.run(f'cat > {target.path("agent.py")}', input=AGENT.encode())
    repo = target.path('repo')
    target.run(f'git init -q -b main {repo} && cd {repo} && git config user.name fixture && git config user.email fixture@example.invalid '
               '&& echo fixture > file.txt && git add file.txt && git commit -qm fixture')
    python = target.run('command -v python3').stdout.decode().strip()
    if not python:
        raise RuntimeError(f'{target.alias} has no python3 (the stand-in agents need it)')
    return python


def start(client, project, title, program, args):
    identity = str(uuid.uuid4())
    client.call('session.start', {'id': identity, 'project_id': project, 'title': title, 'provider': 'Shell',
                                  'program': program, 'args': args}, timeout=60)
    return identity


def rpc(target, commit_delay=0):
    return RemoteRPC(subprocess.Popen(target.channel(target.attach(commit_delay), '-T'),
                                      stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE))


def populate(target, row, python):
    """Starts the row's tasks through a client of the setup's own, which then leaves: the
    helper and its tasks stay, as they do when Noon quits."""
    client = rpc(target, row.commit_delay)
    try:
        hello = client.call('hello', timeout=60)
        project = client.call('project.add', {'path': f'{target.home}/{target.scratch}/repo'})['id']
        archived = []
        for index in range(row.archived):
            archived.append(start(client, project, f'finished demo {index}', '/bin/sh', ['-c', 'true']))
            if len(archived) % 10 == 0 or index == row.archived - 1:
                wanted = set(archived[-10:])
                deadline = time.monotonic() + 60
                while time.monotonic() < deadline:
                    states = {s['id']: s['state'] for s in client.call('snapshot')['sessions']}
                    if all(states.get(i) not in ('preparing', 'running', 'stopping') for i in wanted): break
                    time.sleep(.2)
                for identity in wanted:
                    client.call('session.archive', {'id': identity, 'archived': True})
        agent = f'{target.home}/{target.scratch}/agent.py'
        agents = [start(client, project, f'agent demo {index}', python, [agent, str(rate), str(index)]) for index, rate in enumerate(AGENT_RATES)]
        idle = [start(client, project, f'idle demo {index}', '/bin/sh', ['-i']) for index in range(IDLE)]
        typed = start(client, project, 'typed demo', '/bin/sh', ['-c', f'stty -echo -icanon; printf {READY}; exec cat'])
        if row.processes:
            target.run(f"nohup {python} -c \"import subprocess,time; p=[subprocess.Popen(['sleep','100000']) for _ in range({row.processes})]; time.sleep(100000)\" "
                       '>/dev/null 2>&1 </dev/null &')
            deadline = time.monotonic() + 60
            while int(target.run('pgrep -c -u "$(id -u)" -x sleep || true').stdout or 0) < row.processes:
                if time.monotonic() > deadline: raise RuntimeError(f'{row.processes} processes did not start')
                time.sleep(.5)
        # A history to replay: the 100 KiB/s agents fill the helper's kept megabyte in ten seconds.
        time.sleep(12)
        snapshot = client.call('snapshot')
        states = {s['id']: s['state'] for s in snapshot['sessions']}
        stopped = [i for i in agents + idle + [typed] if states.get(i) != 'running']
        if stopped:
            raise RuntimeError(f'{len(stopped)} of the row\'s tasks are not running: ' + ', '.join(sorted({str(states.get(i)) for i in stopped})))
        return {'helper': hello.get('build') or hello.get('runtime_version'), 'agents': agents, 'idle': idle, 'typed': typed,
                'tasks': len(snapshot['sessions']), 'snapshot_bytes': len(json.dumps(snapshot, separators=(',', ':')))}
    finally:
        client.close()


class PlainEcho:
    """Plain `ssh -tt` to the same computer over the same link: keys typed at a steady
    pace into `cat` behind a raw terminal, each echo timed from when its key was due."""

    def __init__(self, target, through_master=None, compression=False, terminal=True):
        # Without a terminal ssh sends a key at once; with one it sends keys on a 20 ms beat
        # (ObscureKeystrokeTiming, its default), which is what someone typing in `ssh host` gets.
        options = ['-tt' if terminal else '-T', '-o', f'Compression={"yes" if compression else "no"}']
        # A connection of its own otherwise, whatever the account's ssh configuration shares.
        options += ['-o', 'ControlMaster=no', *(['-S', str(through_master)] if through_master else ['-o', 'ControlPath=none'])]
        command = f'stty raw -echo; printf {READY}; exec cat' if terminal else f'printf {READY}; exec cat'
        self.process = subprocess.Popen([*target.ssh(*options), '--', target.alias, command],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0)
        self.seen = b''
        self.stamps = []
        self.lock = threading.Condition()
        self.reader = threading.Thread(target=self.read, daemon=True)
        self.reader.start()
        with self.lock:
            if not self.lock.wait_for(lambda: READY.encode() in self.seen, 60):
                raise RuntimeError('plain ssh never reached its prompt')
            self.seen = b''; self.stamps = []

    def read(self):
        marker = READY.encode()
        ready = False
        while True:
            data = os.read(self.process.stdout.fileno(), 65536)
            now = time.monotonic()
            if not data: return
            with self.lock:
                if not ready:
                    self.seen += data
                    if marker in self.seen:
                        ready = True
                        data = self.seen.split(marker, 1)[1]
                        self.lock.notify_all()
                        # `seen` is cleared by the waiter; what followed the marker is none of ours.
                    continue
                self.seen += data
                self.stamps += [now] * len(data)
                self.lock.notify_all()

    def type(self, keys, per_second, wait=20):
        alphabet = b'abcdefghijklmnopqrstuvwxyz0123456789'
        with self.lock: base = len(self.stamps)
        start = time.monotonic() + .1
        due = []
        for index in range(keys):
            moment = start + index / per_second
            until(moment)
            due.append(moment)
            os.write(self.process.stdin.fileno(), alphabet[index % len(alphabet):index % len(alphabet) + 1])
        with self.lock:
            self.lock.wait_for(lambda: len(self.stamps) >= base + keys, wait)
            stamps = self.stamps[base:base + keys]
            echoed = self.seen[base:base + keys]
        expected = bytes(alphabet[i % len(alphabet)] for i in range(len(echoed)))
        if echoed != expected:
            raise RuntimeError('plain ssh echoed other bytes than the keys typed')
        return [(stamp - moment) * 1000 for stamp, moment in zip(stamps, due)], keys - len(stamps)

    def close(self):
        try: self.process.stdin.close()
        except OSError: pass
        try: self.process.wait(5)
        except subprocess.TimeoutExpired: self.process.kill(); self.process.wait(5)
        self.process.stdout.close()


def calibrate(target, row):
    """Sets the relay's delay so that a byte's round trip through ssh is the row's (sshd, the
    container's network and the relay's timers add a few milliseconds of their own). What a
    round trip then measures."""
    proxy = target.proxy
    proxy.shaped = True
    proxy.rate = row.kbit * 125
    proxy.delay = row.rtt / 2000
    probe = PlainEcho(target, compression=row.compression, terminal=False)
    try:
        for _ in range(6):
            samples, lost = probe.type(16, 16)
            difference = row.rtt - statistics.median(samples) if samples else 0
            if abs(difference) <= 1.5: break
            proxy.delay = max(.0005, proxy.delay + difference / 2000)
        return stats(probe.type(24, 16)[0])
    finally:
        probe.close()


def beside_bulk(target, row, keys=40):
    """Plain ssh's echo while another channel of the same connection downloads all the
    link carries: what a byte written on the host waits behind when the connection is
    full, whichever channel it is on."""
    socket = target.local / 'bulk.sock'
    master = subprocess.Popen([*target.ssh('-N', '-M', '-S', str(socket), '-o', 'ControlMaster=yes', '-o', 'ControlPersist=no',
                                           '-o', f'Compression={"yes" if row.compression else "no"}'), '--', target.alias],
                              stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    bulk = plain = None
    try:
        deadline = time.monotonic() + 30
        while subprocess.run([*target.ssh('-S', str(socket), '-O', 'check'), '--', target.alias], capture_output=True).returncode:
            if time.monotonic() > deadline: raise RuntimeError('the bulk connection did not open')
            time.sleep(.1)
        plain = PlainEcho(target, through_master=socket)
        bulk = subprocess.Popen([*target.ssh('-S', str(socket), '-o', 'ControlMaster=no', '-T'), '--', target.alias, 'cat /dev/urandom'],
                                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(3)
        samples, lost = plain.type(keys, 8, wait=30)
        return stats(samples) | {'lost': lost}
    finally:
        if bulk: bulk.kill(); bulk.wait(5)
        if plain: plain.close()
        subprocess.run([*target.ssh('-S', str(socket), '-O', 'exit'), '--', target.alias], capture_output=True)
        try: master.wait(5)
        except subprocess.TimeoutExpired: master.kill(); master.wait(5)


def measure_app(args, target, row, tasks):
    """The Swift side, with the relay's own byte counts sampled at each phase it names."""
    config = {
        'ssh_config': str(target.config) if target.config else None, 'host': target.alias, 'data': str(target.local / 'client'),
        'script': target.attach(row.commit_delay), 'compression': row.compression,
        'terminal_lane': args.terminal_lane,
        'typed': tasks['typed'], 'resized': tasks['agents'][0], 'reopened': tasks['agents'][-1], 'scrolled': tasks['agents'][-1],
        'agents': tasks['agents'],
        'ready': READY, 'keys': args.keys, 'keys_per_second': 8, 'resizes': args.resizes, 'reopens': args.reopens,
        'scroll_frames': args.scroll_frames, 'settle': 30, 'tee': str(target.local / 'tee.json'),
    }
    path = target.local / 'measure.json'
    path.write_text(json.dumps(config))
    process = subprocess.Popen([str(args.binary), str(path)], stdout=subprocess.PIPE, text=True)
    watchdog = threading.Timer(args.row_timeout, process.kill)
    watchdog.start()
    report, marks = None, {}
    try:
        for line in process.stdout:
            line = line.rstrip('\n')
            if line.startswith('PHASE '):
                marks[line[6:]] = (time.monotonic(), target.proxy.counters() if target.proxy else None)
            elif line.startswith('REPORT '):
                report = json.loads(line[7:])
            elif line:
                print('   ', line, flush=True)
        process.wait()
    finally:
        watchdog.cancel()
        if process.poll() is None: process.kill(); process.wait(5)
        process.stdout.close()
    if report is None:
        return {'failed': f'the measurement ended without a report (exit {process.returncode})'}
    for phase in ('typing', 'resize', 'reopen'):
        begin, end = marks.get(f'{phase} begin'), marks.get(f'{phase} end')
        if begin and end and begin[1] and phase in report:
            seconds = end[0] - begin[0]
            report[phase]['wire_bytes_per_second'] = {way: round((end[1][way] - begin[1][way]) / seconds) for way in ('up', 'down')}
    return report


def old_helper(archive, into):
    machine = {'arm64': 'aarch64'}.get(platform.machine(), platform.machine())
    with zipfile.ZipFile(archive) as bundle:
        names = [name for name in bundle.namelist() if name.endswith(f'Resources/remote/atlas-runtime-linux-{machine}.gz')]
        if not names:
            raise RuntimeError(f'{archive} holds no Linux helper for {machine}')
        into.write_bytes(gzip.decompress(bundle.read(names[0])))
    return into


def verdict(row, result):
    """Whether the row's link's bar is met, and why not."""
    bar = BARS.get((row.rtt, row.kbit))
    typing = result.get('typing') or {}
    echo, plain = typing.get('echo_ms') or {}, (result.get('ssh') or {})
    reasons = []
    dropped = result.get('dropped')
    if result.get('failed'): reasons.append(result['failed'])
    if dropped:
        reasons.append(f"Noon gave the connection up {dropped['after_s']:.0f} s after opening it, while {dropped['during']} ({dropped['why']})")
    elif not echo.get('n'): reasons.append('no echo measured')
    if typing.get('lost'): reasons.append(f"{typing['lost']} keys never echoed")
    if typing.get('mismatch'): reasons.append(typing['mismatch'])
    if (result.get('connect') or {}).get('output_next') and not typing.get('pipelined_pages'):
        reasons.append('the helper offered pipelined output but no pipeline page was consumed while typing')
    if bar and echo.get('n'):
        if echo['p95'] > bar[0]: reasons.append(f"p95 {echo['p95']:.0f} ms over {bar[0]}")
        if echo['max'] > bar[1]: reasons.append(f"max {echo['max']:.0f} ms over {bar[1]}")
    if echo.get('n') and not plain.get('n'): reasons.append('plain ssh was not measured')
    if echo.get('n') and plain.get('n') and echo['p95'] - plain['p95'] > OVER_SSH:
        reasons.append(f"p95 {echo['p95'] - plain['p95']:.0f} ms over ssh's")
    return {'bar': bar, 'met': not reasons, 'reasons': reasons}


def three(value, digits=0):
    if not value or not value.get('n'):
        return '—'
    return '/'.join(f'{value[key]:.{digits}f}' for key in ('p50', 'p95', 'max'))


def shares(traffic, limit=4):
    """The biggest users of the channel's downward bytes, as shares."""
    if not traffic or traffic.get('missing'):
        return 'not counted'
    total = (traffic.get('total') or {}).get('down') or 0
    kinds = sorted(((value.get('down', 0), name) for name, value in traffic.items()
                    if isinstance(value, dict) and name != 'total'), reverse=True)
    return ', '.join(f'{name} {100 * down / total:.0f}%' for down, name in kinds[:limit] if total and down / total >= .01)


def print_row(row, result):
    typing, verdictv = result.get('typing') or {}, result['verdict']
    bar = verdictv['bar']
    print(f"\n{row.name}: {result['link']}" + (f"; {row.what}" if row.what else '') + (' (a bar row)' if row.gate else ''))
    if result.get('failed'):
        print(f"  could not be measured: {result['failed']}")
    print(f"  a round trip {three(result.get('rtt_ms'))} ms")
    print(f"  echo, ms p50/p95/max   Noon {three(typing.get('echo_ms'))}   plain ssh {three(result.get('ssh'))}"
          + (f"   bar {bar[0]}/{bar[1]}" if bar else '') + f"   {'met' if verdictv['met'] else 'MISSED: ' + '; '.join(verdictv['reasons'])}")
    if result.get('ssh_beside_bulk'):
        print(f"  plain ssh beside a download on the same connection   {three(result['ssh_beside_bulk'])}   (what a second channel still waits behind"
              ' when the first keeps this relay full; a real link holds less)')
    connect = result.get('connect') or {}
    def whole(value, otherwise): return f'{value:.0f} ms' if isinstance(value, (int, float)) else otherwise
    if connect:
        print(f"  on connecting: typed terminal's history {whole(connect.get('typed_history_ms'), 'never')}, every terminal's "
              f"{whole(connect.get('all_histories_ms'), 'never')}; {connect.get('tasks', '—')} tasks in the snapshot")

    def channel(label, traffic, wire=None):
        total = (traffic or {}).get('total') or {}
        print(f"  channel {label}   {total.get('down', 0) / 1024:.0f} KiB/s down, {total.get('up', 0) / 1024:.1f} up, {total.get('requests', 0):.0f} requests/s"
              + (f"; on the wire {wire.get('down', 0) / 1024:.0f} down, {wire.get('up', 0) / 1024:.1f} up" if wire else '')
              + (f" ({total.get('down', 0) / wire['down']:.1f}:1 compressed)" if row.compression and wire and wire.get('down') else ''))
        print(f"    by kind (down): {shares(traffic, 6)}")

    if result.get('dropped'):
        channel('until it was given up', result['dropped'].get('bytes_per_second'))
    if typing:
        app = typing.get('app') or {}
        print(f"  the app's own timers   sent {three(app.get('keystroke_sent_ms'))}   output {three(app.get('keystroke_output_ms'))}"
              f"   drawn {three(app.get('keystroke_drawn_ms'))}   (first key of a burst)")
        main = typing.get('main_thread') or {}
        probe = main.get('probe') or {}
        print(f"  Mac main thread while typing   busy {100 * (main.get('busy_share') or 0):.0f}%, longest wait {probe.get('max_ms', 0):.0f} ms, "
              f"{probe.get('over_16_7_ms', 0)} of {probe.get('n', 0)} probes over a frame; keys sent late by {three(typing.get('send_late_ms'), 1)} ms")
        channel('while typing', typing.get('bytes_per_second'), typing.get('wire_bytes_per_second'))
    resize, reopen, scroll = (result.get(key) or {} for key in ('resize', 'reopen', 'scroll'))
    if resize or reopen:
        print(f"  resize to redraw, ms   {three(resize.get('to_redraw_ms'))} (request sent at {three(resize.get('to_request_ms'))})"
              + (f", {resize['lost']} never redrawn" if resize.get('lost') else '')
              + f"   reopen to newest screen   {three(reopen.get('to_newest_ms'))}" + (f", {reopen['lost']} never" if reopen.get('lost') else ''))
    if scroll:
        print(f"  scrolling its history   a frame {three(scroll.get('frame_ms'), 1)} ms, {scroll.get('over_16_7_ms', 0)} of {scroll.get('frames', 0)} over 16.7; "
              f"frames started late by {three(scroll.get('late_ms'), 1)} ms; {scroll.get('history_lines', 0)} lines kept")
    health = result.get('health') or {}
    if health:
        queue, commits, turns = (health.get(key) or {} for key in ('request_queue', 'commits', 'turns'))
        print(f"  helper   request wait p95 {queue.get('p95_ms')} max {queue.get('max_ms')} ms; turn p95 {turns.get('p95_ms')} max {turns.get('max_ms')}; "
              f"commit p95 {commits.get('p95_ms')} ({commits.get('count')} commits)")
    elif connect and not connect.get('health'):
        print('  helper   no runtime.health (older than it)')
    for error in result.get('errors') or []:
        print(f'  error from the app side: {error}')


def measure_row(args, row, helpers):
    """One row in a container of its own, so no row leaves anything for the next."""
    result = {'row': row.name, 'link': row.link, 'what': row.what, 'gate': row.gate}
    stop = threading.Event()
    try:
        with ContainerSSHFixture(network_proxy=True) as fixture:
            known_key(fixture)
            target = Target(fixture.host, fixture.dir, config=fixture.config, proxy=fixture.proxy)
            target.open()
            try:
                python = prepare(target, helpers[row.helper])
                tasks = populate(target, row, python)
            finally:
                target.close()
            result['host'] = {key: tasks[key] for key in ('helper', 'tasks', 'snapshot_bytes')}
            result['rtt_ms'] = calibrate(target, row)
            if row.stall:
                def stalls():
                    while not stop.wait(row.stall[1]): fixture.proxy.stall(row.stall[0])
                threading.Thread(target=stalls, daemon=True).start()
            plain = PlainEcho(target, compression=row.compression)
            try:
                samples, lost = plain.type(args.keys, 8)
                result['ssh'] = stats(samples) | {'lost': lost}
            finally:
                plain.close()
            if row.kbit and row.gate and args.bulk:
                result['ssh_beside_bulk'] = beside_bulk(target, row)
            result.update(measure_app(args, target, row, tasks))
    except Unavailable: raise
    except Exception as error:
        result['failed'] = result.get('failed') or f'{type(error).__name__}: {error}'
    finally:
        stop.set()
    result['verdict'] = verdict(row, result)
    return result


def elf_machine(path):
    """The processor a Linux binary is built for, as `uname -m` names it."""
    header = Path(path).read_bytes()[:20]
    return {0xB7: 'aarch64', 0x3E: 'x86_64'}.get(int.from_bytes(header[18:20], 'little')) if header[:4] == b'\x7fELF' else None


def tell(text):
    """To the terminal, which may be gone: that must not stop a cleanup."""
    try: print(text, file=sys.stderr, flush=True)
    except (OSError, ValueError): pass


def leave(target, scratch):
    """Ends what this run started on the user's computer, and nothing else: its tasks
    (asked through its own helper), that helper, then whatever still runs from its
    folder, then the folder."""
    try:
        client = rpc(target)
        try:
            client.call('hello', timeout=30)
            for session in client.call('snapshot')['sessions']:
                if session['state'] in ('preparing', 'running'):
                    try: client.call('session.stop', {'id': session['id']}, timeout=30)
                    except Exception: pass
            deadline = time.monotonic() + 30
            while time.monotonic() < deadline and any(s['state'] in ('preparing', 'running', 'stopping') for s in client.call('snapshot')['sessions']):
                time.sleep(.5)
            try: client.call('shutdown', timeout=10)
            except Exception: pass
        finally:
            client.close()
    except Exception as error:
        tell(f'  its helper did not answer at the end ({error}); ending its processes by their folder')
    # Bracketed, so the pattern never matches the shell that runs it.
    pattern = shlex.quote('[' + scratch[0] + ']' + scratch[1:] + '/')
    folder = f'"$HOME"/{shlex.quote(scratch)}'
    # Gone only when that computer says so: `checked` comes last, and no answer is not a yes.
    said = []
    try:
        said = target.run(f'command -v pgrep >/dev/null || {{ echo no-pgrep; exit; }}; pkill -u "$(id -u)" -f {pattern}; sleep 1; '
                          f'pkill -KILL -u "$(id -u)" -f {pattern}; sleep 1; rm -rf {folder}; test -e {folder} && echo folder; '
                          f'pgrep -u "$(id -u)" -f {pattern} >/dev/null && echo processes; echo checked', check=False, timeout=60).stdout.decode().split()
    except Exception as error:
        tell(f'  cleaning up failed: {error}')
    if said == ['checked']: return True
    tell(f"""  NOT CLEANED UP on {target.alias} ({', '.join(x for x in said if x != 'checked') or 'it did not answer'}): the folder ~/{scratch} and what runs from it may remain.
  To remove them there:  pkill -f {pattern}; rm -rf {folder}""")
    return False


def measure_host(args, helpers):
    """`--host`: the user's own computer as their ssh reaches it; one row, no relay."""
    row = Row('host', 0, 0, what=f'{args.host} as it is')
    scratch = '.noon-st1-' + uuid.uuid4().hex[:8]
    result = {'row': row.name, 'link': 'as it is', 'what': row.what, 'gate': False}
    with tempfile.TemporaryDirectory(prefix='noon-st1-') as local:
        target = Target(args.host, local, config=args.ssh_config, scratch=scratch)
        made = False
        try:
            target.open()
            machine = target.run('uname -sm').stdout.decode().split()
            if machine[:1] != ['Linux'] or machine[1:] not in (['x86_64'], ['aarch64']):
                raise RuntimeError(f'Noon supports Linux on Intel and ARM computers; {args.host} is {" ".join(machine)}')
            if elf_machine(helpers['current']) != machine[1]:
                raise RuntimeError(f'{args.host} is {machine[1]} and {helpers["current"]} is built for {elf_machine(helpers["current"])}: pass --helper')
            if target.run(f'test -e "$HOME"/{shlex.quote(scratch)}', check=False).returncode == 0:
                raise RuntimeError(f'~/{scratch} already exists on {args.host}')
            made = True
            print(f'Everything goes in ~/{scratch} on {args.host}, removed at the end.', flush=True)
            python = prepare(target, helpers['current'])
            tasks = populate(target, row, python)
            result['host'] = {key: tasks[key] for key in ('helper', 'tasks', 'snapshot_bytes')}
            probe = PlainEcho(target, terminal=False)
            try: result['rtt_ms'] = stats(probe.type(24, 16)[0])
            finally: probe.close()
            plain = PlainEcho(target)
            try:
                samples, lost = plain.type(args.keys, 8)
                result['ssh'] = stats(samples) | {'lost': lost}
            finally:
                plain.close()
            result.update(measure_app(args, target, row, tasks))
        except Exception as error:
            result['failed'] = result.get('failed') or f'{type(error).__name__}: {error}'
        finally:
            try:
                if made: result['removed'] = leave(target, scratch)
            finally:
                try: target.close()
                except Exception as error: print(f'  closing the connection failed: {error}', file=sys.stderr)
    result['verdict'] = verdict(row, result)
    return result


def agree(first, second, tolerance=.15):
    """Whether two runs tell the same story row by row: the same verdict, echo p95 within
    15 % where either measured it, and the connection given up in the same phase or in
    neither. Exit 1 when a bar row differs, is in one run only, or none was compared."""
    one, two = ({row['row']: row for row in json.loads(Path(path).read_text())['rows']} for path in (first, second))
    apart, compared = False, 0
    for name in dict.fromkeys([*one, *two]):
        pair = one.get(name), two.get(name)
        gate = any(run and run.get('gate') for run in pair)
        if None in pair:
            different, text = ['in one run only'], ''
        else:
            compared += gate
            different, said = [], []
            a, b = (((run.get('typing') or {}).get('echo_ms') or {}).get('p95') for run in pair)
            phases = [(run.get('dropped') or {}).get('during') for run in pair]
            if a is not None and b is not None:
                difference = abs(a - b) / max(a, b, 1)
                said.append(f'echo p95 {a:.0f} and {b:.0f} ms, {100 * difference:.0f}% apart')
                if difference > tolerance: different.append('over 15%')
            elif a is not None or b is not None: different.append('echo measured in one run only')
            if any(phases):
                said.append(f"the connection given up while {phases[0] or 'never'} and {phases[1] or 'never'}")
                if phases[0] != phases[1]: different.append('not alike')
            if any(run.get('failed') or run.get('skipped') for run in pair): different.append('not measured')
            elif pair[0]['verdict']['met'] != pair[1]['verdict']['met']: different.append('one met its bar, the other missed')
            text = '; '.join(said)
        if gate and different: apart = True
        print(f'{name}: {text}' + (f"  DIFFERENT{'' if gate else ' (a reference row)'}: {', '.join(different)}" if different else ''))
    if not compared: print('No bar row is in both runs.')
    return 1 if apart or not compared else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--binary', type=Path, help='the built Swift side (scripts/measure_ssh_typing.sh passes it)')
    parser.add_argument('--json', type=Path, help='where to write everything measured')
    parser.add_argument('--only', help='comma-separated rows: ' + ', '.join(row.name for row in ROWS + EXTRA))
    parser.add_argument('--keys', type=int, default=240, help='keys typed, 8 a second (240 is 30 s)')
    parser.add_argument('--resizes', type=int, default=6)
    parser.add_argument('--reopens', type=int, default=3)
    parser.add_argument('--scroll-frames', type=int, default=300)
    parser.add_argument('--no-bulk', dest='bulk', action='store_false', help="skip plain ssh's echo beside a download")
    parser.add_argument('--no-terminal-lane', dest='terminal_lane', action='store_false', help='measure the primary channel alone')
    parser.add_argument('--row-timeout', type=float, default=600)
    machine = {'arm64': 'aarch64'}.get(platform.machine(), platform.machine())
    parser.add_argument('--helper', type=Path, default=ROOT / f'Runtime/target/{machine}-unknown-linux-musl/remote/atlas-runtime',
                        help='the Linux helper built from this checkout')
    parser.add_argument('--assert-helper', type=Path, default=ROOT / f'Runtime/target/assert/{machine}-unknown-linux-musl/remote-dev/atlas-runtime',
                        help='the same built with debug assertions (the slow-disk row)')
    parser.add_argument('--old-app', type=Path, default=ROOT / 'build/RC18/Noon-0.4.3-arm64-signed-801a05e.zip',
                        help="a published Noon ZIP whose helper is the old-helper row's")
    parser.add_argument('--host', help='measure this computer of your own instead (an alias your ssh knows)')
    parser.add_argument('--ssh-config', type=Path, help='with --host: the ssh configuration to read instead of your own')
    parser.add_argument('--agree', nargs=2, metavar='JSON', help='compare two runs instead of measuring')
    args = parser.parse_args()
    if args.agree:
        return agree(*args.agree)
    # Ended from outside, it still cleans up (the container; with --host, what it put there).
    endings = (signal.SIGTERM, signal.SIGHUP)
    def end(number, _):
        # Once: a closing terminal says it again, and that mustn't cut the cleanup short.
        # (Not SIG_IGN, which the cleanup's own ssh would inherit.)
        for ending in endings: signal.signal(ending, lambda *_: None)
        sys.exit(128 + number)
    for ending in endings: signal.signal(ending, end)
    if not args.binary or not args.binary.is_file():
        parser.error('run scripts/measure_ssh_typing.sh, which builds the Swift side')
    if not args.helper.is_file():
        print(f'Not run: no Linux helper at {args.helper} (see --help for how to build it).', file=sys.stderr)
        return 2
    helpers = {'current': args.helper}
    report = {'commit': subprocess.run(['git', '-C', str(ROOT), 'rev-parse', '--short=10', 'HEAD'], capture_output=True, text=True).stdout.strip(),
              'keys': args.keys, 'bars': {f'{rtt} ms, {kbit} kbit/s': bar for (rtt, kbit), bar in BARS.items()}, 'rows': []}

    def save():
        if args.json:
            args.json.parent.mkdir(parents=True, exist_ok=True)
            args.json.write_text(json.dumps(report, indent=1) + '\n')

    if args.host:
        result = measure_host(args, helpers)
        report['rows'].append(result); save()
        print_row(Row('host', 0, 0, what=result['what']), result)
        return 2 if result.get('failed') or result.get('removed') is False else 0 if result['verdict']['met'] else 1
    rows = ROWS
    if args.only:
        wanted = args.only.split(',')
        known = {row.name: row for row in ROWS + EXTRA}
        unknown = [name for name in wanted if name not in known]
        if unknown: parser.error('unknown rows: ' + ', '.join(unknown))
        rows = [known[name] for name in wanted]
    skipped = []
    with tempfile.TemporaryDirectory(prefix='noon-st1-helpers-') as folder:
        if any(row.helper == 'assert' for row in rows):
            if args.assert_helper.is_file(): helpers['assert'] = args.assert_helper
            else: skipped += [(row, f'no helper with debug assertions at {args.assert_helper}') for row in rows if row.helper == 'assert']
        if any(row.helper == 'old' for row in rows):
            if args.old_app.is_file(): helpers['old'] = old_helper(args.old_app, Path(folder) / 'old-atlas-runtime')
            else: skipped += [(row, f'no published Noon ZIP at {args.old_app}') for row in rows if row.helper == 'old']
        for row, why in skipped:
            print(f'\n{row.name}: not run: {why}')
            report['rows'].append({'row': row.name, 'link': row.link, 'what': row.what, 'gate': row.gate, 'skipped': why,
                                   'verdict': {'bar': BARS.get((row.rtt, row.kbit)), 'met': False, 'reasons': [f'not run: {why}']}})
        save()
        missed, failed = False, bool(skipped)
        for row in rows:
            if row.helper not in helpers: continue
            print(f'\n… {row.name} ({row.link})', flush=True)
            try:
                result = measure_row(args, row, helpers)
            except Unavailable as error:
                print(f'Not run: {error}', file=sys.stderr)
                return 2
            report['rows'].append(result); save()
            print_row(row, result)
            sys.stdout.flush()
            if result.get('failed'): failed = True
            if row.gate and not result['verdict']['met']: missed = True
    gates = [result for result in report['rows'] if result['gate']]
    print('\n' + '=' * 78)
    print(f"{'row':<19}{'link':<22}{'Noon echo p50/p95/max':<24}{'plain ssh':<16}{'bar':<10}verdict")
    for result in report['rows']:
        bar = result['verdict']['bar']
        print(f"{result['row']:<19}{result['link']:<22}{three((result.get('typing') or {}).get('echo_ms')):<24}{three(result.get('ssh')):<16}"
              f"{(str(bar[0]) + '/' + str(bar[1])) if bar else '—':<10}{'not measured' if result.get('failed') or result.get('skipped') else 'met' if result['verdict']['met'] else 'MISSED'}"
              + ('' if result['gate'] else '  (reference)'))
    if gates:
        print(f"\n{sum(1 for result in gates if result['verdict']['met'])} of {len(gates)} bar rows met their bar.")
    if args.json: print(f'Everything measured: {args.json}')
    return 2 if failed else 1 if missed else 0


if __name__ == '__main__':
    sys.exit(main())
