#!/usr/bin/env python3
"""CO3: merge forecasts. Three real tasks change one file of a project,
uncommitted: two on the same line, one on another. `project.coordination.read`
forecasts each live pair that shares a path, and each task against the
project's branch. Each forecast is checked against a real `git merge`:
- the tasks' states are committed in a scratch clone, then merged there;
- the conflicted paths must be the same.

Also checked:
- the agents' index files are unchanged (inode and bytes);
- the forecast leaves no Git operation in the tasks' activity;
- the objects it writes are bounded;
- a commit on the project's branch is forecast against each task;
- a merge driver makes forecasts unavailable.
Real runtime, real PTY sessions, real files."""
import os
import shutil
import time
import subprocess
import tempfile
import unittest
from pathlib import Path

import test_codegraph_overlay as overlay

LINES = ''.join(f'line {n}\n' for n in range(1, 13))


def git(path, *args, check=True):
    return subprocess.run(['git', '-C', str(path), *args], check=check, capture_output=True, text=True)


class ForecastTests(overlay.CodegraphOverlayTests):
    test_tasks_overlays_follow_their_worktrees = None
    test_changed_files_carry_their_edges_and_a_new_base_checks_them_again = None
    test_overlays_of_tasks_the_runtime_no_longer_has_go_after_a_base = None
    test_a_child_past_its_memory_limit_after_deltas_recycles_and_the_overlays_land = None

    def setUp(self):
        super().setUp()
        (self.repo/'src/lines.txt').write_text(LINES)
        self.git('add', '-A')
        self.git('commit', '-qm', 'lines')
        self.mapped()

    def coordination(self):
        return self.client.call('project.coordination.read', {'id': self.project})

    def counted(self):
        """`activity.read`'s `forecasts` for the project (CO5 review)."""
        return (self.client.call('activity.read', {'limit': 1}).get('coordination', {}).get(self.project) or {}).get('forecasts')

    def forecasts(self):
        reply = self.coordination()
        pairs = {(p['a'], p['b']): p.get('forecast') for p in reply['pairs']}
        targets = {t['session']: t.get('target_forecast') for t in reply['tasks']}
        return reply, pairs, targets

    def settled(self, expected_pairs, revision=None):
        def ready():
            reply, pairs, targets = self.forecasts()
            meta = reply.get('forecast') or {}
            return (len(pairs) == expected_pairs and all(f and f['result'] != 'pending' for f in pairs.values())
                    and all(f and f['result'] != 'pending' for f in targets.values())
                    and meta.get('stale') is False)
        self.until(ready, 'the forecasts', 60)
        return self.forecasts()

    def edit(self, workspace, line, text):
        lines = LINES.splitlines(keepends=True)
        lines[line - 1] = text + '\n'
        (Path(workspace)/'src/lines.txt').write_text(''.join(lines))

    def real_merge(self, ours, theirs):
        """The conflicted paths of merging `theirs` into `ours`, each a
        workspace committed in a scratch clone, as Git would."""
        scratch = Path(tempfile.mkdtemp(dir=self.root))
        clone = scratch/'clone'
        subprocess.run(['git', 'clone', '-q', str(self.repo), str(clone)], check=True)
        for name, workspace in (('ours', ours), ('theirs', theirs)):
            head = git(workspace, 'rev-parse', 'HEAD').stdout.strip()
            git(clone, 'checkout', '-q', '-B', name, head)
            shutil.copyfile(Path(workspace)/'src/lines.txt', clone/'src/lines.txt')
            git(clone, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qam', name, '--allow-empty')
        git(clone, 'checkout', '-q', 'ours')
        merged = git(clone, '-c', 'user.name=t', '-c', 'user.email=t@t', 'merge', '-q', '--no-edit', 'theirs', check=False)
        conflicted = set(git(clone, 'diff', '--name-only', '--diff-filter=U').stdout.split())
        shutil.rmtree(scratch)
        return merged.returncode == 0, conflicted

    def objects(self):
        out = git(self.repo, 'count-objects', '-v').stdout
        values = dict(line.split(': ') for line in out.splitlines())
        return int(values['count']) + int(values['in-pack'])

    def index_identity(self, workspace):
        path = Path(git(workspace, 'rev-parse', '--path-format=absolute', '--git-path', 'index').stdout.strip())
        stat = path.stat()
        return stat.st_ino, stat.st_size, path.read_bytes()

    def test_forecasts_match_real_merges_and_touch_no_agent_s_index(self):
        self.assertIn('coordination_forecast_v1', self.client.call('hello')['capabilities'])
        a, b, c = self.start_shell(), self.start_shell(), self.start_shell()
        wa, wb, wc = (Path(s['workspace']) for s in (a, b, c))
        indexes = {s['id']: self.index_identity(Path(s['workspace'])) for s in (a, b, c)}
        # CO3 repair's review: a stat-dirty tracked file (touched, same bytes)
        # is one a porcelain `diff` would refresh into the agent's index.
        for s in (a, b, c):
            later = time.time() + 5
            os.utime(Path(s['workspace'])/'src/b.js', (later, later))
        before = self.objects()
        self.edit(wa, 1, 'line one by A')
        self.edit(wb, 1, 'line one by B')
        self.edit(wc, 12, 'line twelve by C')
        reply, pairs, targets = self.settled(3)
        key = lambda x, y: tuple(sorted((x['id'], y['id'])))
        for x, y, wx, wy in ((a, b, wa, wb), (a, c, wa, wc), (b, c, wb, wc)):
            pair = key(x, y)
            forecast = pairs[pair]
            # The pair's `a` is ours (merge-tree's first commit), as the runtime merges them.
            ours, theirs = (wx, wy) if pair[0] == x['id'] else (wy, wx)
            clean, conflicted = self.real_merge(ours, theirs)
            self.assertEqual(forecast['result'], 'clean' if clean else 'conflicts', (pair, forecast))
            if not clean:
                self.assertEqual({p['path'] for p in forecast['paths']}, conflicted)
                self.assertEqual(forecast['count'], len(conflicted))
        self.assertEqual(pairs[key(a, b)]['result'], 'conflicts')
        self.assertEqual(pairs[key(a, b)]['paths'][0]['path'], 'src/lines.txt')
        self.assertEqual(pairs[key(a, c)]['result'], 'clean')
        # CO7: the merge order. C and one of A and B merge cleanly together
        # first (the earlier in session order); the other then conflicts with
        # that one in its file.
        order = reply['merge_order']
        first_of_ab = min(a['id'], b['id'])
        other_of_ab = max(a['id'], b['id'])
        self.assertEqual(order['first'], sorted([first_of_ab, c['id']]))
        self.assertEqual(order['then'], [{'session': other_of_ab, 'conflicts': [{'with': first_of_ab, 'count': 1}]}])
        self.assertEqual(order['unknown'], [])
        # Against the project's branch, nothing moved there: each merges cleanly.
        self.assertEqual({s: f['result'] for s, f in targets.items()}, {s['id']: 'clean' for s in (a, b, c)})
        self.assertEqual(reply['forecast']['target_ref'], git(self.repo, 'symbolic-ref', 'HEAD').stdout.strip())
        # The agents' indexes are as they were, and the forecasts were no Git
        # operation of theirs.
        for s in (a, b, c):
            self.assertEqual(self.index_identity(Path(s['workspace'])), indexes[s['id']])
            ops = [e for e in self.events(s) if e['kind'] == 'git_operation']
            self.assertEqual(ops, [], s['id'])
        # CO3 review: what it wrote went to its private store, none of it to
        # the user's repository.
        self.assertEqual(self.objects(), before)
        # A finished forecast is counted on activity pages (CO5 review).
        first = self.counted()
        self.assertGreaterEqual(first or 0, 1)
        # The project's branch moves: the target forecast follows (30 s at most).
        lines = LINES.splitlines(keepends=True)
        lines[0] = 'line one on the branch\n'
        (self.repo/'src/lines.txt').write_text(''.join(lines))
        self.git('commit', '-qam', 'branch moves')
        def target_conflicts():
            _, _, targets = self.forecasts()
            return targets[a['id']]['result'] == 'conflicts' and targets[c['id']]['result'] == 'clean'
        self.until(target_conflicts, "the branch's move forecast", 60)
        self.assertGreater(self.counted(), first, "the new forecast moved the count")
        _, _, targets = self.forecasts()
        self.assertEqual([p['path'] for p in targets[b['id']]['paths']], ['src/lines.txt'])
        clean, conflicted = self.real_merge(self.repo, wa)
        self.assertFalse(clean)
        self.assertEqual(conflicted, {'src/lines.txt'})

    def test_a_split_index_leaves_nothing_in_an_agent_s_gitdir(self):
        """CO3 review: with `core.splitIndex` a private index would write its
        shared index into the worktree's gitdir, and, expiring at once,
        delete the agent's own."""
        self.git('config', 'core.splitIndex', 'true')
        self.git('config', 'splitIndex.sharedIndexExpire', 'now')
        a, b = self.start_shell(), self.start_shell()
        for s in (a, b):
            git(s['workspace'], 'status', '--porcelain')  # the agent's own index, split
        gitdirs = {s['id']: Path(git(s['workspace'], 'rev-parse', '--path-format=absolute', '--git-dir').stdout.strip())
                   for s in (a, b)}
        listed = {s: sorted(p.name for p in d.iterdir()) for s, d in gitdirs.items()}
        self.edit(Path(a['workspace']), 1, 'A')
        self.edit(Path(b['workspace']), 1, 'B')
        # A folder replaced by a file, too (`update-index --replace`).
        (Path(b['workspace'])/'src/app.js').unlink()
        (Path(b['workspace'])/'src/app.js').mkdir()
        (Path(b['workspace'])/'src/app.js/inner.js').write_text('inner\n')
        reply, pairs, targets = self.settled(1)
        self.assertEqual([f['result'] for f in pairs.values()], ['conflicts'], pairs)
        for s in (a, b):
            self.assertEqual(sorted(p.name for p in gitdirs[s['id']].iterdir()), listed[s['id']])
            self.assertEqual(git(s['workspace'], 'status', '--porcelain', check=False).returncode, 0)

    def test_a_merge_driver_makes_forecasts_unavailable(self):
        self.git('config', 'merge.custom.driver', 'true')
        a, b = self.start_shell(), self.start_shell()
        self.edit(Path(a['workspace']), 1, 'A')
        self.edit(Path(b['workspace']), 1, 'B')
        reply, pairs, targets = self.settled(1)
        self.assertEqual([f['result'] for f in pairs.values()], ['unavailable'])
        self.assertEqual(list(pairs.values())[0]['reason'], 'merge_driver_configured')
        self.assertEqual({f['reason'] for f in targets.values()}, {'merge_driver_configured'})



class IgnoreRetryTests(ForecastTests):
    """#189: Git failing to say which new files are ignored cost their tasks' forecasts
    until the next commit. Nothing is edited, committed or refreshed after it."""
    # Only its own: the others run above and in their own suite.
    for name in dir(ForecastTests):
        if name.startswith('test_'):
            locals()[name] = None
    del name

    def setUp(self):
        self.logs = Path(tempfile.mkdtemp(prefix='atlas-ignore-git-'))
        self.addCleanup(shutil.rmtree, self.logs, True)
        # While `fail` exists the code graph's own ignore checks fail (never the watchers').
        wrapper = self.logs/'git'
        wrapper.write_text(f'''#!/bin/sh
case "$*" in *check-ignore*) if [ -e "{self.logs}/fail" ]; then
  case "$(/bin/ps -o command= -p $PPID)" in *" index "*) echo "$PWD" >> "{self.logs}/failed"; cat > /dev/null; exit 128;; esac
fi;; esac
exec /usr/bin/git "$@"
''')
        wrapper.chmod(0o755)
        os.environ['ATLAS_TEST_GIT'] = str(wrapper)
        self.addCleanup(os.environ.pop, 'ATLAS_TEST_GIT', None)
        super().setUp()

    def failed(self):
        log = self.logs/'failed'
        return len(log.read_text().splitlines()) if log.exists() else 0

    def test_forecasts_return_by_themselves_after_an_ignore_check_failed(self):
        tasks = [self.start_shell() for _ in range(3)]
        for number, task in enumerate(tasks):
            self.edit(Path(task['workspace']), 1, f'line one by {number}')
        self.settled(3)
        (self.logs/'fail').touch()
        for number, task in enumerate(tasks):
            (Path(task['workspace'])/'src/new.txt').write_text(f'new in {number}\n')
        limited = lambda: all(f and f['result'] == 'unavailable' for f in self.forecasts()[1].values())
        self.until(lambda: self.failed() >= 3 and limited(), 'the forecasts are lost', 30)
        # A cause that stays isn't asked about in a loop: a listing and the watchers' own
        # deltas for each task, not dozens.
        before = self.failed(); time.sleep(5)
        self.assertLessEqual(self.failed(), before + 9)
        (self.logs/'fail').unlink()
        back = lambda: (lambda pairs: len(pairs) == 3 and all(f and f['result'] == 'conflicts' and f['count'] == 2 for f in pairs.values()))(self.forecasts()[1])
        self.until(back, 'all three forecasts are back', 60)


    def test_a_restart_lists_what_was_left_incomplete(self):
        task = self.start_shell(); new = Path(task['workspace'])/'src/new.txt'
        self.edit(Path(task['workspace']), 1, 'edited')
        self.until(lambda: self.files(task), 'the edit', 30)
        (self.logs/'fail').touch(); new.write_text('new\n')
        # Saved as incomplete, not only failed: closing before that loses the delta itself.
        self.until(lambda: self.failed() and self.live()[task['id']]['tracking_limited'], 'the check fails', 30)
        self.client.close()
        (self.logs/'fail').unlink()
        self.client = overlay.runtime.Client(self.directory)
        self.until(lambda: any('src/new.txt' in str(f) or 'c3JjL25ldy50eHQ=' in str(f) for f in self.files(task)), 'the new file, with nothing edited', 60)


if __name__ == '__main__':
    unittest.main()
