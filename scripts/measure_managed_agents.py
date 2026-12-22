#!/usr/bin/env python3
"""MG13: how well Noon kept several agents informed in a stretch of ordinary work.

Read-only: Noon's database, the project's Git (refs and reflogs) and, for what each
agent heard and when it called a tool, Claude Code's own session files. It prints counts,
file paths and ids; never a prompt, a command, a message or a reply. Codex's agents have
no session files here, so for them only Noon's journal counts.

    scripts/measure_managed_agents.py --from '2026-12-21 23:20' --to '2026-12-22 00:05'

--journal and --merges read copies (a JSON object a line) in place of the database, whose
journal keeps its newest 4,096 records. What the data can't show (a branch deleted since,
no session files) is "not measured", never a pass. Exit status 1: a bar was missed; 2:
none was, but not every bar could be measured.

The bars, for a session of five or more tasks: no landing taken by a subagent; no false
"old versions"; no merge journaled as edits; every landing told within the agent's next two
tool calls; at most 5 of 50 contested writes with no note.
"""
import argparse
import base64
import bisect
import collections
import datetime
import json
import os
import re
import sqlite3
import subprocess
import sys
import urllib.parse
from pathlib import Path

APP = Path.home() / 'Library/Application Support/dev.thenoonlight.atlas'
SENTENCE = re.compile(r'\s+(?=Noon: )')
# A tool call can finish while a landing is still being written down (MG4 holds it 2 s).
SETTLE = 2_500


def when(text):
    try:
        return int(text)
    except ValueError:
        return int(datetime.datetime.fromisoformat(text).timestamp() * 1000)


def clock(ms):
    return datetime.datetime.fromtimestamp(ms / 1000).strftime('%H:%M:%S')


def path_of(record):
    try:
        return base64.b64decode(record.get('file_id') or '').decode()
    except ValueError:
        return ''


def lines(path):
    with open(path, errors='replace') as file:
        for line in file:
            try:
                yield json.loads(line)
            except ValueError:
                pass


class Missing(Exception):
    """Nothing can be measured without it."""


class Data:
    """What the database (or the copies) says."""

    def __init__(self, args):
        file = args.data_dir / 'atlas.sqlite3'
        if not file.is_file():
            raise Missing(f'There is no database at {file}.')
        uri = f'file:{urllib.parse.quote(str(file))}?mode=ro'
        base = sqlite3.connect(uri, uri=True)
        base.execute('pragma query_only=1')
        base.row_factory = sqlite3.Row
        def rows(table):
            return [dict(r) for r in base.execute(f'select * from {table}')]
        self.journal = list(lines(args.journal)) if args.journal else [
            json.loads(r['data']) for r in base.execute('select data from activity order by seq')]
        self.merges = list(lines(args.merges)) if args.merges else rows('integrations')
        # A runtime from before MG7 has no such table (None): not the same as no move.
        self.moves = rows('branch_moves') if base.execute(
            "select 1 from sqlite_master where name='branch_moves'").fetchone() else None
        self.sessions = {}
        for row in rows('sessions'):
            record = json.loads(row['data']) if 'data' in row else row
            self.sessions[record['id']] = record
        self.projects = {}
        for row in rows('projects'):
            record = json.loads(row['data']) if 'data' in row else row
            self.projects[record['id']] = record


class Agent:
    """One task: what it and its subagents heard, and their tool calls."""

    def __init__(self, ident, transcripts, start, end):
        self.id = ident
        self.heard = []     # (at, caller or '', text, whether a tool call carried it)
        self.calls = []     # when each of the main agent's tool calls finished
        self.runs = []      # (start, end, writes) of each of its shell and edit calls
        self.names = set()
        self.files = [p for folder in transcripts.glob(f'*{ident}*') for p in folder.glob('**/*.jsonl')]
        for path in self.files:
            open_calls = {}
            for row in lines(path):
                for key in ('aiTitle', 'customTitle', 'agentName', 'title'):
                    if row.get('type') in ('ai-title', 'custom-title', 'agent-name') and row.get(key):
                        self.names.add(row[key])
                if not row.get('timestamp'):
                    continue
                at = when(row['timestamp'].replace('Z', '+00:00'))
                if not start <= at <= end:
                    continue
                caller = row.get('agentId') or (path.stem if path.stem != ident else '')
                content = (row.get('message') or {}).get('content')
                for part in content if isinstance(content, list) else []:
                    if part.get('type') == 'tool_use':
                        open_calls[part['id']] = at
                    elif part.get('type') == 'tool_result' and part.get('tool_use_id') in open_calls:
                        self.runs.append((open_calls.pop(part['tool_use_id']), at))
                        if not caller:
                            self.calls.append(at)
                note = row.get('attachment') or {}
                if note.get('type') == 'hook_additional_context':
                    text = note.get('content')
                    text = ' '.join(text) if isinstance(text, list) else str(text)
                    for part in SENTENCE.split(text):
                        if part.startswith('Noon:'):
                            self.heard.append((at, caller, part, 'ToolUse' in (note.get('hookEvent') or '')))
        self.heard.sort()
        self.calls.sort()
        self.runs.sort()


class Repository:
    def __init__(self, folder):
        self.folder = folder

    def git(self, *args):
        env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        env['GIT_OPTIONAL_LOCKS'] = '0'
        done = subprocess.run(['git', '-C', self.folder, *args], capture_output=True, text=True, env=env)
        return done.stdout if done.returncode == 0 else None

    def reflog(self, branch):
        """Oldest first: (at in ms, commit, what moved it); None once the branch is gone."""
        out = self.git('reflog', 'show', '--date=unix', '--format=%H%x09%gd%x09%gs', branch, '--')
        if not out:
            return None
        found = []
        for line in out.splitlines():
            commit, name, why = line.split('\t', 2)
            stamp = re.search(r'@\{(\d+)\}', name)
            if stamp:
                found.append((int(stamp.group(1)) * 1000, commit, why))
        return found[::-1]

    def holds(self, commit, landed):
        return self.git('merge-base', '--is-ancestor', landed, commit) is not None

    def changed(self, old, new):
        return set((self.git('diff', '--name-only', '--no-renames', '-z', old, new) or '').split('\0')) - {''}


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--from', dest='start', required=True, help="a local time ('2026-12-21 23:20') or ms")
    parser.add_argument('--to', dest='end', required=True)
    parser.add_argument('--project', help='its id or its start; the busiest by default')
    parser.add_argument('--data-dir', type=Path, default=APP)
    parser.add_argument('--transcripts', type=Path, default=Path.home() / '.claude/projects')
    parser.add_argument('--journal', type=Path)
    parser.add_argument('--merges', type=Path)
    parser.add_argument('--verbose', action='store_true', help='each case, by id, time and path')
    args = parser.parse_args()
    start, end = when(args.start), when(args.end)
    try:
        data = Data(args)
    except (Missing, sqlite3.Error, OSError) as error:
        print(f'Nothing measured. {error}')
        return 2
    journal = [r for r in data.journal if start <= r['at'] <= end]
    count = collections.Counter(r['project_id'] for r in journal)
    project = next((p for p, _ in count.most_common() if p.startswith(args.project or '')), None)
    if project is None:
        print('Nothing was journaled in that time.')
        return 2
    journal = [r for r in journal if r['project_id'] == project]
    cut = bool(data.journal) and min(r['at'] for r in data.journal) > start
    if cut:
        print(f'The journal begins at {clock(min(r["at"] for r in data.journal))}: earlier edits are gone.')
    ids = sorted({r['session_id'] for r in journal})
    agents = {i: Agent(i, args.transcripts, start, end) for i in ids}
    for ident, agent in agents.items():
        session = data.sessions.get(ident) or {}
        agent.names |= {session.get(k) for k in ('title', 'user_title', 'agent_title')} - {None, ''}
    known = {i for i in ids if agents[i].files}
    record = data.projects.get(project) or {}
    root = record.get('path') or record.get('root') or ''
    if not Path(root, '.git').exists():
        print(f"Nothing measured. The project's folder isn't there: {root or 'unknown'}.")
        return 2
    repo = Repository(root)
    reflogs = {i: repo.reflog((data.sessions.get(i) or {}).get('branch') or f'atlas/{i}') for i in ids}
    said = (lambda *a: print('   ', *a)) if args.verbose else (lambda *a: None)
    print(f'{len(ids)} tasks, {len(known)} with session files, {clock(start)}–{clock(end)}')
    missed, unmeasured = [], []
    if cut:
        unmeasured.append("Git's writes and contested writes before the journal begins")
    gone = [i for i in ids if reflogs[i] is None]
    if gone:
        print('Their branches are gone, so what they took from main is unknown: ' + ', '.join(i[:8] for i in gone))

    def took(ident, landed, before):
        """When this task's branch first held the landed commit."""
        return next((at for at, commit, _ in reflogs[ident] or []
                     if start - 86_400_000 < at <= before and repo.holds(commit, landed)), None)

    def names_of(ident):
        """A task's names, also of one that wrote nothing in that time."""
        session = data.sessions.get(ident) or {}
        names = {session.get(k) for k in ('title', 'user_title', 'agent_title')} - {None, ''}
        return names | (agents[ident].names if ident in agents else set())

    # 1. Landings: who was told, after how long and how many of its tool calls.
    landings = [m for m in data.merges if m['project_id'] == project and m['state'] == 'completed'
                and m.get('result_commit') and start <= m['updated_at'] <= end]
    # MG7: main moved by something that was no task's landing.
    if data.moves is None:
        unmeasured.append("news of main's own commits (a runtime from before MG7)")
    landings += [dict(m, session_id='') for m in data.moves or []
                 if m['project_id'] == project and start <= m['updated_at'] <= end]
    silent_tasks = set()  # running at a landing, with nothing to say what they heard
    delays, late, subagents, itself, untold, unknown = [], 0, 0, 0, 0, 0
    print(f'Landings and other moves of the branch: {len(landings)}')
    for m in sorted(landings, key=lambda m: m['updated_at']):
        running = set(json.loads(m.get('live_sessions') or '[]')) | set(json.loads(m.get('took_sessions') or '[]'))
        names = names_of(m['session_id'])
        if m['session_id'] and not names:
            unknown += 1
            continue
        silent_tasks |= running - known
        for ident in sorted(running & known):
            agent, at = agents[ident], m['updated_at']
            told = [(t, c, tool) for t, c, text, tool in agent.heard if t >= at and (
                'merged into' in text and any(n in text for n in names) if m['session_id'] else ' gained ' in text)]
            mine, by_tool = next(((t, tool) for t, c, tool in told if not c), (None, False))
            other = next((t for t, c, _ in told if c), None)
            if other is not None:
                subagents += 1
            have = took(ident, m['result_commit'], end)
            calls = [t for t in agent.calls if t > at + SETTLE]
            if mine is None and have is not None:
                itself += 1
                call = bisect.bisect_left(calls, have) + 1
                late += call > 2
                outcome = f'took it itself at {clock(have)}, in call {call}'
            elif mine is None and not calls:
                outcome = 'made no call after it'
            elif mine is None and ident in gone:
                unknown += 1
                outcome = 'never told; whether it took it is unknown'
            elif mine is None:
                untold += 1
                outcome = f'never told, over {len(calls)} calls'
            else:
                # The call that carried it counts: its note is written no later than its end.
                call = bisect.bisect_left(calls, mine) + by_tool
                delays.append((mine - at) / 1000)
                late += call > 2
                outcome = f'told after {(mine - at) / 1000:.0f} s, ' + (
                    f'by call {call}' if by_tool else f'after {call} calls')
            said(clock(at), m['session_id'][:8] or 'main', '→', ident[:8], outcome,
                 '(a subagent heard it)' if other is not None else '')
    delays.sort()
    if delays:
        print(f'  told: {len(delays)}, half within {delays[len(delays) // 2]:.0f} s, the slowest {delays[-1]:.0f} s')
    print(f'  after more than two calls: {late}; never: {untold}; took it itself first: {itself}; '
          f'heard by a subagent: {subagents}; unknown: {unknown}')
    if not known:
        unmeasured.append('news and landings (no session files)')
    elif silent_tasks:
        unmeasured.append('what these heard (no session files): ' + ', '.join(sorted(i[:8] for i in silent_tasks)))
    if known and unknown:
        unmeasured.append(f'{unknown} landings (no name, or the branch is gone)')
    missed += [name for name, bad in [('a landing taken by a subagent', subagents),
                                      ('a landing told late or never', late + untold)] if bad]

    # 2. News that was false or said twice.
    false = twice = 0
    for ident in sorted(known):
        seen = set()
        for at, caller, text, _ in agents[ident].heard:
            if not any(words in text for words in ('merged into', ' gained ', 'old version')):
                continue
            # MG7: the branch's own commits, the newest move by then.
            move = max((m for m in data.moves or [] if m['project_id'] == project
                        and start <= m['updated_at'] <= at), key=lambda m: m['updated_at'], default=None)
            if move and (' gained ' in text or '(new commits' in text) and 'old version' in text:
                have = took(ident, move['result_commit'], at)
                if have is not None:
                    false += 1
                    said('false:', ident[:8], clock(at), "had taken main's own commits at", clock(have))
            # The text's landing: each named task's newest by then.
            newest = {m['session_id']: m for m in sorted(data.merges, key=lambda m: m['updated_at'])
                      if m['project_id'] == project and m.get('result_commit')
                      and start <= m['updated_at'] <= at}
            for m in newest.values():
                if 'old version' in text and any(n in text for n in names_of(m['session_id'])):
                    have = took(ident, m['result_commit'], at)
                    if have is not None:
                        false += 1
                        said('false:', ident[:8], clock(at), 'had taken', m['session_id'][:8], 'at', clock(have))
            key = (caller, re.sub(r'\d+ (s|min|h) ago', '', text))
            if key in seen:
                twice += 1
                said('twice:', ident[:8], clock(at))
            seen.add(key)
    print(f'False "old versions": {false}; news said twice: {twice}')
    if false:
        missed.append('a false "old versions"')
    elif gone and known:
        unmeasured.append('false "old versions" (branches gone)')

    # 3. Git's writes journaled as an agent's edits: what a clean merge brought, in its seconds.
    edits = [(r['at'], r['session_id'], path_of(r)) for r in journal if r['kind'] == 'edit']
    by_git = set()
    for ident in ids:
        log = reflogs[ident] or []
        for (_, old, _), (at, new, why) in zip(log, log[1:]):
            if not start <= at <= end or not re.search(r'Fast-forward|Merge made|^reset|^pull', why):
                continue
            brought = repo.changed(old, new)
            wrote = {e for e in edits if e[1] == ident and at - 3_000 <= e[0] <= at + 3_000 and e[2] in brought}
            if wrote:
                said('Git wrote:', ident[:8], clock(at), len(wrote), 'files journaled as edits')
            by_git |= wrote
    print(f"Git's writes journaled as edits: {len(by_git)}")
    if by_git:
        missed.append("a merge journaled as edits")
    elif gone:
        unmeasured.append("Git's writes (branches gone)")

    # 4. Contested writes: a tool call that wrote a file another task had changed by then.
    first = {}
    for at, ident, path in edits:
        if (at, ident, path) not in by_git:
            first.setdefault((ident, path), at)
    notes = collections.defaultdict(list)
    for r in journal:
        if r['kind'] == 'advice' and r.get('value') == 'note':
            notes[r['session_id'], path_of(r)].append(r['at'])
    writes, silent = set(), set()
    for at, ident, path in edits:
        if (at, ident, path) in by_git or not any(
                p == path and who != ident and t < at for (who, p), t in first.items()):
            continue
        runs = agents[ident].runs
        run = next((r for r in reversed(runs) if r[0] - 500 <= at <= r[1] + 2_000), None)
        call = run[0] if run else at
        if (ident, path, call) in writes:
            continue
        writes.add((ident, path, call))
        warned = any(t <= at for t in notes[ident, path]) or any(
            t <= at and (path in text or path.rsplit('/', 1)[-1] in text) for t, _, text, _ in agents[ident].heard)
        if not warned:
            silent.add((ident, path, call))
            said('no note:', ident[:8], clock(at), path)
    share = f' ({100 * len(silent) / len(writes):.0f} %)' if writes else ''
    print(f'Contested writes: {len(writes)}, with no note before: {len(silent)}{share}')
    if gone:  # Git's writes can't be told from the agents' there
        unmeasured.append('contested writes (branches gone; the numbers may hold what Git wrote)')
    elif len(silent) * 10 > len(writes):
        missed.append('more than 1 in 10 contested writes with no note')

    # 5. How much each agent was told.
    print('Told to each agent (main / subagents, characters):')
    for ident in ids:
        heard = agents[ident].heard
        print(f'  {ident[:8]}  {sum(not c for _, c, _, _ in heard):3} / {sum(bool(c) for _, c, _, _ in heard):3}, '
              f'{sum(len(t) for _, _, t, _ in heard)}' + ('' if ident in known else '  (no session files)'))
    if len(ids) < 5:
        print('Fewer than five tasks: the bars are for five or more.')
    if missed:
        print('Missed: ' + '; '.join(missed))
    if unmeasured:
        print('Not measured: ' + '; '.join(unmeasured))
    if not missed and not unmeasured:
        print('Every bar is met.')
    return 1 if missed else 2 if unmeasured else 0


if __name__ == '__main__':
    sys.exit(main())
