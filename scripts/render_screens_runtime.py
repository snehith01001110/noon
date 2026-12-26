#!/usr/bin/env python3
"""PL0: a stand-in runtime for scripts/render_screens.sh. It answers the app's requests
from made-up data (scripts/fixtures/screens/runtime.json) and never touches a repository,
a process or the user's data.

    render_screens_runtime.py FIXTURE_DIR LOG [--empty]

A response in runtime.json is either the result itself or {"_by": PARAM, "values":
{VALUE: result}, "default": result} to answer by one of the request's parameters.
`session.output` sends the task's terminal/<id>.txt once. A project named in "_maps" gets
its map from a scripts/dump_map.py dump (publication.json, files.json, summary.json,
file_edges.json), served as the runtime serves them. Methods the fixture lacks, and requests it fails on, are
answered with an error and named in LOG (render_screens --check fails on any)."""
import base64
import hashlib
import json
import re
import struct
import sys
from pathlib import Path

fixture_dir, log_path = Path(sys.argv[1]), Path(sys.argv[2])
empty = '--empty' in sys.argv[3:]
fixture = json.loads((fixture_dir / 'runtime.json').read_text())
log = log_path.open('a')
RECORDS = ('entities', 'relations', 'evidence', 'contexts', 'coverage', 'occurrences')
maps = {}
for project, folder in fixture.get('_maps', {}).items():
    dump = (fixture_dir / folder).resolve()
    publication = json.loads((dump / 'publication.json').read_text())
    maps[project] = {'publication': publication, 'files': json.loads((dump / 'files.json').read_text()),
                     'summary': json.loads((dump / 'summary.json').read_text()),
                     'file_edges': json.loads((dump / 'file_edges.json').read_text()) if (dump / 'file_edges.json').exists() else None}
if '--layout-fixture' in sys.argv[3:]:
    start = sys.argv.index('--layout-fixture', 3) + 1
    project, publication_path = sys.argv[start:start + 2]
    maps[project]['publication'] = json.loads(Path(publication_path).read_text())


def map_answer(method, params):
    """The map methods for a project with a dump; None for any other request."""
    found = maps.get(params.get('id'))
    if method == 'activity.read':
        return None
    if not found:
        return None
    publication = found['publication']
    if method == 'project.architecture.read':
        header = {k: v for k, v in publication.items() if k not in RECORDS}
        return {'full': header, 'job': {'generation': publication['generation'], 'state': 'idle'},
                'settings': {'read_everything': True}}
    if method == 'project.architecture.records':
        return {'records': publication[params['collection']]}
    if method == 'project.map.files':
        return found['files'][0]
    if method == 'project.map.edge_summary':
        return found['summary']
    if method == 'project.map.file_edges' and found['file_edges']:
        return found['file_edges']
    if method == 'project.map.edges':
        return {'revision': found['files'][0]['revision'], 'edges': [], 'truncated': False}
    if method == 'project.map.live':
        return {'status': 'complete', 'revision': 1, 'sessions': fixture.get('_live', {}).get(params['id'], [])}
    return None


def new_text(path):
    """A file's text: the fixture's own (files/<name>, ED3), the new side of its patch in
    "_patches", else a made-up line."""
    own = fixture_dir / 'files' / Path(path).name
    if own.exists():
        return own.read_text()
    patch = fixture.get('_patches', {}).get(path)
    if patch:
        body = patch.split('\n@@', 1)[1].split('\n', 1)[1]
        return ''.join(line[1:] + '\n' for line in body.split('\n') if line and line[0] in ' +')
    return f'// {path}: made-up content for the renders.\n'


TOKENS = re.compile(r"""(?P<comment>//[^\n]*|/\*.*?\*/)|(?P<string>"[^"\n]*"|'[^'\n]*'|`[^`]*`)"""
                    r"""|(?P<keyword>\b(?:import|from|export|const|let|class|interface|function|return|if|else|for|of|new|async|await|"""
                    r"""private|readonly|constructor|this|type|try|catch|switch|case|default|get|throw)\b)"""
                    r"""|(?P<constant>\b(?:true|false|null|undefined)\b)|(?P<number>\b\d[\d_]*\b)"""
                    r"""|(?P<type>\b[A-Z][A-Za-z]*[a-z][A-Za-z]*\b)|(?P<function>\b[a-z]\w*(?=\())|(?P<property>(?<=\.)[a-z]\w*)""", re.S)
CLASSES = ('keyword', 'string', 'comment', 'number', 'function', 'type', 'constant', 'property')


def toy_spans(text):
    """Syntax spans as files.read sends them (base64 of packed start, end, class): enough of
    TypeScript for a render, not what the real runtime computes."""
    spans = b''
    for found in TOKENS.finditer(text):
        start = len(text[:found.start()].encode())
        spans += struct.pack('<IIB', start, start + len(found.group().encode()), CLASSES.index(found.lastgroup))
    return base64.b64encode(spans).decode()


def answer(method, params):
    if method == 'snapshot' and empty:
        return {'projects': [], 'drafts': [], 'sessions': [], 'login_environment_ready': True}
    if method == 'session.output':
        if params.get('after', 0):
            return {'chunks': [], 'first_available': 1, 'retention_bytes': 1048576, 'truncated': False, 'more': False}
        path = fixture_dir / 'terminal' / f"{params['id']}.txt"
        text = path.read_text().replace('\n', '\r\n') if path.exists() else ''
        data = base64.b64encode(text.encode()).decode()
        return {'chunks': [{'seq': 1, 'data': data}] if text else [], 'first_available': 1,
                'retention_bytes': 1048576, 'truncated': False, 'more': False}
    if method == 'session.diff':
        # The file asked for, by its id (base64 of its path, `untracked:` for a new file).
        file_id = params['file_id']
        path = base64.b64decode(file_id.removeprefix('untracked:')).decode()
        patch = fixture.get('_patches', {}).get(path)
        if patch is None:
            body = ''.join(f'+{line}\n' for line in [f'# {path}', '', 'Made-up content for the renders.'])
            patch = f'diff --git a/{path} b/{path}\nnew file mode 100644\n--- /dev/null\n+++ b/{path}\n@@ -0,0 +1,3 @@\n{body}'
        reply = {'session_id': params['id'], 'file_id': file_id, 'path': path, 'patch': patch,
                 'binary': False, 'truncated': False, 'observed_at': 1794800600000}
        # PL8: spans the real runtime computed for the patch (diff_highlights_v1).
        spans = fixture.get('_patch_highlights', {}).get(path)
        if params.get('highlight') and spans:
            reply.update(language='typescript', highlights=spans, highlights_truncated=False)
        return reply
    if method == 'project.repository.log':
        # GH1: the status's commits are the whole history.
        commits = fixture['project.repository.status']['default']['commits']
        return {'from': commits[0]['sha'], 'commits': [], 'more': False, 'total': len(commits) if params.get('count') else None}
    if method == 'project.repository.commit':
        # GH1: a status commit, changing the files the fixture has patches for (and two more).
        commits = fixture['project.repository.status']['default']['commits']
        found = next((c for c in commits if c['sha'] == params['sha']), commits[0])
        files = [{'id': base64.b64encode(p.encode()).decode(), 'path': p, 'old_path': None, 'status': 'M',
                  'additions': sum(1 for l in patch.split('\n') if l.startswith('+') and not l.startswith('+++')),
                  'deletions': sum(1 for l in patch.split('\n') if l.startswith('-') and not l.startswith('---')), 'binary': False}
                 for p, patch in fixture.get('_patches', {}).items()]
        files.append({'id': base64.b64encode(b'src/webhooks/backoff.ts').decode(), 'path': 'src/webhooks/backoff.ts', 'old_path': None,
                      'status': 'A', 'additions': 3, 'deletions': 0, 'binary': False})
        files.append({'id': base64.b64encode(b'docs/retries.md').decode(), 'path': 'docs/retries.md', 'old_path': 'docs/old-retries.md',
                      'status': 'R', 'additions': 0, 'deletions': 0, 'binary': False})
        return {'sha': found['sha'], 'short': found['short'], 'parents': found['parents'] or ['1f3a9c0000000000000000000000000000000000'],
                'compared_to': (found['parents'] or ['1f3a9c0000000000000000000000000000000000'])[0], 'author': found['author'],
                'time': found['time'], 'committer': found['author'], 'committed': found['time'], 'refs': found['refs'],
                'subject': found['subject'], 'body': 'Deliveries that fail are tried again after 1, 4 and 16 seconds,\nthen given up with a note in the log.',
                'files': files, 'files_truncated': False, 'changed': len(files),
                'additions': sum(f['additions'] for f in files), 'deletions': sum(f['deletions'] for f in files), 'observed_at': 1794800600000}
    if method == 'project.repository.commit_diff':
        path = base64.b64decode(params['file_id']).decode()
        patch = fixture.get('_patches', {}).get(path)
        if patch is None:
            body = ''.join(f'+{line}\n' for line in [f'// {path}', 'export const made = "up";', ''])
            patch = f'diff --git a/{path} b/{path}\nnew file mode 100644\n--- /dev/null\n+++ b/{path}\n@@ -0,0 +1,3 @@\n{body}'
        reply = {'session_id': '', 'file_id': params['file_id'], 'path': path, 'patch': patch, 'binary': False,
                 'truncated': False, 'observed_at': 1794800600000}
        spans = fixture.get('_patch_highlights', {}).get(path)
        if params.get('highlight') and spans:
            reply.update(language='typescript', highlights=spans, highlights_truncated=False)
        return reply
    if method == 'files.read':
        # A file's text: the new side of its patch in "_patches", else a made-up line.
        file_id = params['id']
        path = base64.b64decode(file_id.removeprefix('untracked:')).decode()
        if path.endswith('.pdf'):
            # ED2: a file Noon can't show as text; made up, so there is nothing to preview.
            return {'id': file_id, 'path': path, 'size': 184320, 'kind': 'binary', 'truncated': False, 'lossy': False,
                    'observed_at': 1794800600000}
        if path.endswith('.png'):
            data = (fixture_dir / 'files' / Path(path).name).read_bytes()
            return {'id': file_id, 'path': path, 'size': len(data), 'kind': 'image', 'truncated': False, 'lossy': False,
                    'observed_at': 1794800600000, 'base64': base64.b64encode(data).decode()}
        text = new_text(path)
        if params['root'] == 'computer':
            path = '/' + path
        coloured = params.get('highlight') and path.endswith('.ts')
        return {**({'highlights': toy_spans(text)} if coloured else {}), 'digest': hashlib.sha256(text.encode()).hexdigest(),
                'id': file_id, 'path': path, 'size': len(text.encode()), 'kind': 'text', 'truncated': False,
                'lossy': False, 'observed_at': 1794800600000, 'content': text, 'line_count': text.count('\n'),
                'language': 'typescript' if path.endswith('.ts') else None, 'highlights_truncated': False}
    if method == 'files.search':
        # FF1: made-up lines holding the query (any case), from "_search": [[path, [lines]]].
        query = params['query'].lower()
        files = []
        for path, lines in fixture.get('_search', []):
            lines = lines if lines is not None else new_text(path).split('\n')
            found = []
            for number, text in enumerate(lines, 1):
                at = text.lower().find(query)
                if not query or at < 0:
                    continue
                start = len(text) - len(text.lstrip(' '))
                ranges, offset = [], at
                while offset >= 0:
                    ranges.append([len(text[:offset].encode()), len(text[:offset + len(query)].encode())])
                    offset = text.lower().find(query, offset + len(query))
                found.append({'line': number, 'preview_start': start, 'preview': text[start:], 'ranges': ranges})
            if found:
                files.append({'id': base64.b64encode(path.encode()).decode(), 'path': path, 'lines': found, 'line_count': len(found)})
        return {'root_path': '/Users/demo/noon', 'files': files, 'file_count': len(files),
                'line_count': sum(len(f['lines']) for f in files), 'searched': 412,
                'skipped': {'binary': 3, 'too_large': 0, 'unreadable': 0}, 'truncated': False, 'stopped': None,
                'observed_at': 1794800600000}
    if method == 'terminal.list':
        # T1: the user's own terminals, from "_terminals" (none for an empty store).
        terminals = [] if empty else fixture.get('_terminals', [])
        return {'terminals': terminals, 'running': len(terminals), 'limit': 16}
    if method == 'terminal.output':
        text = fixture.get('_terminal_output', '') if params.get('after', 0) == 0 else ''
        data = base64.b64encode(text.replace('\n', '\r\n').encode()).decode()
        return {'chunks': [{'seq': 1, 'data': data}] if text else [], 'first_available': 1, 'retention_bytes': 1048576,
                'truncated': False, 'more': False, 'ended': False, 'exit_code': None}
    if method in ('terminal.input', 'terminal.resize', 'terminal.close'):
        return {'queued': True}
    if method == 'files.search.cancel':
        return {'stopped': 0}
    if method == 'session.footprint':
        # PA4: New Task asks for running tasks' footprints; the renders have none.
        return {'status': 'none'}
    if method == 'session.workspace.cleanup.status':
        return {'version': 1, 'session_id': params['id'], 'kind': 'not_requested'}
    mapped = map_answer(method, params)
    if mapped is not None:
        return mapped
    if method == 'activity.read':
        page = dict(fixture.get('activity.read') or {'events': []})
        page['architecture'] = {p: {'generation': m['publication']['generation'], 'state': 'idle'} for p, m in maps.items()}
        page['codegraph'] = {p: {'state': 'complete', 'generation': m['publication']['generation'],
                                 'files_done': m['files'][0]['files_total'], 'files_total': m['files'][0]['files_total']}
                             for p, m in maps.items()}
        return page
    if method not in fixture:
        raise KeyError(method)
    result = fixture[method]
    if isinstance(result, dict) and '_by' in result:
        key = params.get(result['_by'])
        key = json.dumps(key, sort_keys=True) if isinstance(key, (dict, list)) else key
        if key in result['values']:
            return result['values'][key]
        if 'default' in result:
            return result['default']
        raise KeyError(f'{method} {key}')
    return result


for line in sys.stdin:
    request = json.loads(line)
    method, params = request['method'], request.get('params') or {}
    reply = {'version': 1, 'id': request['id']}
    try:
        reply['result'] = answer(method, params)
    except KeyError as missing:
        log.write(f'unanswered {missing.args[0]}\n'); log.flush()
        reply['error'] = {'code': 'operation_failed', 'message': 'Not in the made-up data.'}
    except Exception as failure:  # never die: every later screen would show a lost runtime
        log.write(f'failed {method}: {type(failure).__name__}: {failure}\n'); log.flush()
        reply['error'] = {'code': 'operation_failed', 'message': 'The made-up data failed.'}
    print(json.dumps(reply), flush=True)
    if method == 'shutdown':
        break
