#!/usr/bin/env python3
"""NL0: everything a finished or removed task has left on this computer. Read-only.

    scripts/leftover_audit.py --data <Noon's data folder> [--project <repository>]...
                              [--home <home>] [--temporary <folder>]... [--json]

Looks in Noon's data folder, in the repository of each project it knows (and each
--project), in what Claude Code and Codex keep in the home folder, and in the temporary
folders. Prints one line for each leftover, its kind first; exits 1 if there are any, 2 if
it couldn't look.

A task in Noon's list is no leftover: its workspace, branch and history stay while it
does. A removed one (`archived`) should have left nothing. A freed one keeps its record
alone. What a project, a branch or a file of the user's own holds is never reported.

It never writes: Git is only asked (optional locks off), and the database is read from a
copy, since SQLite changes and locks a journal's index (-shm) even to read it. scripts/test_nothing_left.py (NL9) runs it after
every way a task can end."""
import argparse, contextlib, errno, json, os, re, shutil, socket, sqlite3, subprocess, sys, tempfile, time
from pathlib import Path

UUID = re.compile(r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
# Per task, in the data folder (server/copying.rs) and in its metadata.
TASK_FOLDERS = ('stop-marks', 'task-setup', 'conversations')
FINDER = '.DS_Store'
ENDED = ('stopped', 'exited', 'failed', 'interrupted')
# Temporary folders of Noon's processes, and the socket each binds (private_tmp.rs).
SOCKETS = {'atlas-git-': 'trace.sock', 'atlas-hooks-': 'events.sock', 'atlas-codex-': 'events.sock'}
# What the app and the runtime make for one use.
ONE_USE = ('atlas-attr-', 'atlas-index-', 'noon-diagnostics-', 'noon-feedback-', 'noon-ssh-')


def git(repository, *arguments):
    """Git's answer, or None. Repository hooks and monitors aren't started."""
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env['GIT_OPTIONAL_LOCKS'] = '0'
    done = subprocess.run(['git', '-C', str(repository), '-c', 'core.fsmonitor=false', *arguments],
                          env=env, stdin=subprocess.DEVNULL, capture_output=True)
    return done.stdout.decode('utf-8', 'surrogateescape') if done.returncode == 0 else None


@contextlib.contextmanager
def database(data):
    """A copy of the runtime's database, taken again while a checkpoint moves the journal
    into it. A journal still being written ends at its last whole transaction."""
    files = [data / f'atlas.sqlite3{end}' for end in ('', '-wal')]
    with tempfile.TemporaryDirectory(prefix='leftover-audit-') as scratch:
        for _ in range(20):
            before = files[0].stat()
            for source in files:
                copy = Path(scratch, source.name)
                copy.unlink(missing_ok=True)
                with contextlib.suppress(FileNotFoundError):
                    shutil.copyfile(source, copy)
            after = files[0].stat()
            if (before.st_mtime_ns, before.st_size) == (after.st_mtime_ns, after.st_size):
                break
            time.sleep(.1)
        else:
            raise OSError("the database didn't stay still long enough to copy")
        with contextlib.closing(sqlite3.connect(Path(scratch, files[0].name))) as db:
            yield db


def in_use(folder, socket_name):
    """As the runtime's own sweep (private_tmp.rs): a folder is a live process's while its
    socket has a receiver. Connecting sends nothing."""
    path = folder / socket_name
    if path.is_symlink():
        return True
    if not path.exists():
        return False
    with contextlib.closing(socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)) as probe:
        try:
            probe.connect(str(path))
        except OSError as error:
            return error.errno not in (errno.ECONNREFUSED, errno.ENOENT)
    return True


class Audit:
    def __init__(self, data, projects=(), home=None, temporary=()):
        # As the runtime stores it: a workspace's path is compared as text.
        self.data = Path(os.path.realpath(data))
        self.workspaces = self.data / 'workspaces'
        self.home, self.temporary = home and Path(home), [Path(t) for t in temporary]
        self.found = []
        self.tasks, self.cleanups, self.keys, self.removing, self.others = {}, {}, [], set(), set()
        self.emptied, self.interrupted = set(), set()
        repositories = {os.path.realpath(p) for p in projects}
        if (self.data / 'atlas.sqlite3').exists():
            with database(self.data) as db:
                for identity, record in db.execute('SELECT id, data FROM sessions'):
                    self.tasks[identity] = json.loads(record)
                repositories |= {os.path.realpath(p) for (p,) in db.execute('SELECT path FROM projects')}
                for table in ('projects', 'drafts'):
                    self.others |= {identity for (identity,) in db.execute(f'SELECT id FROM {table}')}
                for key, value in db.execute('SELECT key, value FROM metadata'):
                    kind, _, identity = key.partition(':')
                    self.keys.append(key)
                    if kind == 'workspace_cleanup':
                        self.cleanups[identity] = json.loads(value)['phase']
                    elif kind == 'workspace_freed':
                        self.emptied.add(identity)
                    elif kind == 'workspace_interrupted':
                        self.interrupted.add(identity)
                    elif kind == 'workspace_discard':
                        self.removing.add(identity)
        self.repositories = sorted(map(Path, repositories))

    def add(self, kind, where, why):
        self.found.append({'kind': kind, 'where': str(where), 'why': why})

    def freed(self, identity):
        # The second is how 0.6.0 and earlier noted it.
        return identity in self.emptied or self.cleanups.get(identity, {}).get('phase') == 'Completed'

    def gone(self, identity):
        """Why nothing of this task should be left, or None while it may be."""
        task = self.tasks.get(identity)
        if task is None:
            return 'no task has this id'
        if task.get('archived'):
            return 'its task was removed'
        return 'its workspace was freed' if self.freed(identity) else None

    def task_of(self, path):
        """The task whose workspace holds `path`, by its name, or None."""
        try:
            first = Path(path).relative_to(self.workspaces).parts[0]
        except (ValueError, IndexError):
            return None
        return first if UUID.fullmatch(first) else None

    # Noon's data folder.
    def data_folder(self):
        for item in entries(self.workspaces):
            if item.name == FINDER:
                continue
            if not UUID.fullmatch(item.name):
                self.add('stray file', item, "it is in no task's workspace")
            elif why := self.gone(item.name):
                self.add('workspace', item, why)
        for item in entries(self.data / 'task-temp'):
            if UUID.fullmatch(item.name) and (why := self.gone(item.name)):
                self.add('task temporary folder', item, why)
        # AT1: files sent for a task that hasn't started: kept while it waits for a merge, else a day.
        for item in entries(self.data / 'attachment-uploads'):
            if item.name in self.tasks:
                self.add('unmoved attachments', item, 'its task started without them')
            elif f'start_after:{item.name}' not in self.keys:
                newest = max(os.lstat(path).st_mtime for path in [item, *entries(item)])
                if time.time() - newest > 24 * 60 * 60:
                    self.add('unused attachments', item, 'no task started with them for a day')
        for item in entries(self.data / 'removing'):
            self.add('files being deleted', item, 'their deletion has not finished')
        for identity, phase in sorted(self.cleanups.items()):
            if phase.get('phase') != 'Completed':
                self.add('unfinished cleanup', identity, phase.get('reason') or phase.get('phase'))
        for item in entries(self.data / 'saving'):
            self.add('unfinished save', item, 'the note of a save under way')
        for identity in sorted(self.interrupted):
            self.add('unfinished cleanup', identity, 'an earlier version stopped partway')
        for identity in sorted(self.removing):
            self.add('unfinished removal', identity, 'the user confirmed it')
        for identity, task in sorted(self.tasks.items()):
            if task.get('archived'):
                self.add('record', identity, 'its task was removed')
            # A creation that failed may have made nothing.
            elif task.get('state') in ENDED and task.get('base_commit') and not self.freed(identity) \
                    and not os.path.lexists(self.workspaces / identity):
                self.add('unfinished freeing', identity, 'its workspace is gone and its task is not marked freed')
        for name in TASK_FOLDERS:
            for item in entries(self.data / name):
                match = UUID.search(item.name)
                if match and match.group() not in self.tasks:
                    self.add('task file', item, 'no task has this id')
        for key in sorted(self.keys):
            kind, _, identity = key.partition(':')
            # A project being set up has an operation's id until it ends.
            if kind != 'project_setup' and UUID.fullmatch(identity) and identity not in self.tasks and identity not in self.others:
                self.add('stored setting', key, 'nothing has this id')

    # The user's repository.
    def repository(self, root):
        common = git(root, 'rev-parse', '--path-format=absolute', '--git-common-dir')
        if common is None:
            self.add('unreadable project', root, "its repository couldn't be read")
            return
        common = Path(common.rstrip('\n'))
        ours = 0
        for item in entries(common / 'worktrees'):
            try:
                pointer = Path(os.fsdecode((item / 'gitdir').read_bytes()).rstrip('\n'))
            except OSError:
                continue
            workspace = Path(os.path.normpath(item / pointer)).parent
            identity = self.task_of(workspace)
            if identity is None:
                continue
            own = workspace == self.workspaces / identity
            why = self.gone(identity) or (None if workspace.exists() else 'its folder is gone')
            if why:
                self.add('worktree record' if own else "worktree record of an agent's", item, why)
            ours += own
        branches = (git(root, 'for-each-ref', '--format=%(refname:short)', 'refs/heads/atlas/') or '').split()
        for branch in branches:
            identity = branch.partition('/')[2]
            if UUID.fullmatch(identity) and (why := self.gone(identity)):
                self.add('branch', f'{root}: {branch}', why)
        settings = git(root, 'config', '--local', '--null', '--name-only', '--get-regexp', r'^branch\.atlas/') or ''
        for section in sorted({key.rpartition('.')[0] for key in settings.split('\0') if key}):
            branch = section.partition('.')[2]
            if UUID.fullmatch(branch.partition('/')[2]) and branch not in branches:
                self.add('branch settings', f'{common / "config"}: {branch}', 'the branch is gone')
        home = common / 'atlas-iso'
        try:
            kept = json.loads((home / 'state.json').read_text())['active_worktrees']
        except (OSError, ValueError, KeyError):
            kept = {}
        for branch, entry in sorted(kept.items()):
            identity = self.task_of(entry.get('path', ''))
            if identity and (why := self.gone(identity)):
                self.add('ISO entry', f'{home / "state.json"}: {branch}', why)
            ours += identity is None
        if not ours:
            for item in (home, common / 'atlas-operation.lock'):
                if os.path.lexists(item):
                    self.add("Noon's own file", item, 'no workspace of this repository is left')
        saves = git(root, 'ls-files', '--others', '-z', '--', ':(glob)**/.noon-write-*') or ''
        for name in filter(None, saves.split('\0')):
            self.add('unfinished save', Path(root, name), 'the save it belonged to ended')

    # The home folder: Claude Code's and Codex's own records of a workspace.
    def agents(self):
        if self.home is None:
            return
        prefix = encoded(self.workspaces) + '-'
        for parent in [self.home / '.claude/projects', *self.temporary]:
            for item in entries(parent):
                match = UUID.match(item.name[len(prefix):]) if item.name.startswith(prefix) else None
                if match and (why := self.gone(match.group())):
                    self.add('Claude Code history' if parent.name == 'projects' else 'agent temporary folder', item, why)
        try:
            known = json.loads((self.home / '.claude.json').read_text()).get('projects', {})
        except (OSError, ValueError):
            known = {}
        for path in sorted(known):
            identity = self.task_of(path)
            if identity and (why := self.gone(identity)):
                self.add('Claude Code entry', f'{self.home / ".claude.json"}: {path}', why)
        for item in sorted((self.home / '.codex/sessions').rglob('*.jsonl')):
            try:
                with item.open() as lines:
                    about = json.loads(lines.readline())
                identity = self.task_of(about['payload']['cwd'])
            except (OSError, ValueError, KeyError, TypeError):
                continue
            if identity and (why := self.gone(identity)):
                self.add('Codex history', item, why)

    def temporary_files(self):
        """Noon's own, whichever Noon made them: /tmp is shared by all."""
        for parent in self.temporary:
            for item in entries(parent):
                kind = re.match(r'(atlas-(?:git|hooks|codex)-)[A-Za-z0-9]{1,16}$', item.name)
                try:
                    about = item.lstat()
                    if about.st_uid != os.getuid():
                        continue
                    if kind:
                        # Younger than a minute, its socket may not be bound yet.
                        if time.time() - about.st_mtime >= 60 and not in_use(item, SOCKETS[kind[1]]):
                            self.add('temporary folder', item, 'its process ended')
                    elif item.name == 'Noon Diagnostics.zip' or item.name.startswith(ONE_USE):
                        if item.name.startswith('noon-ssh-') and any(True for _ in item.iterdir()):
                            continue  # a host's connection
                        self.add('temporary folder', item, 'it was for one use')
                except FileNotFoundError:
                    continue  # gone meanwhile

    def run(self):
        self.data_folder()
        for root in self.repositories:
            self.repository(root)
        self.agents()
        self.temporary_files()
        return self.found


def entries(folder):
    try:
        return sorted(folder.iterdir())
    except (FileNotFoundError, NotADirectoryError):
        return []


def encoded(path):
    """A folder's name in ~/.claude/projects."""
    return re.sub(r'[^A-Za-z0-9]', '-', str(path))


def leftovers(data, projects=(), home=None, temporary=()):
    return Audit(data, projects, home, temporary).run()


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--data', required=True, type=Path)
    parser.add_argument('--project', action='append', default=[], type=Path)
    parser.add_argument('--home', type=Path)
    parser.add_argument('--temporary', action='append', default=[], type=Path)
    parser.add_argument('--json', action='store_true')
    options = parser.parse_args()
    try:
        found = leftovers(options.data, options.project, options.home, options.temporary)
    except (OSError, ValueError, KeyError, sqlite3.Error) as error:
        print(f"leftover_audit: couldn't look: {error}", file=sys.stderr)
        return 2
    if options.json:
        print(json.dumps(found, indent=1))
    else:
        for each in found:
            print(f"{each['kind']}: {each['where']} ({each['why']})")
        print(f'{len(found)} left behind')
    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
