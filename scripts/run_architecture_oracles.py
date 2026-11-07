#!/usr/bin/env python3
"""Checks real publications against the architecture oracles (SM06+).

Every case is materialized in a temporary repository named after its repository
entity: a corpus case is cloned at its pinned commit, a synthetic case is built
from files.json. A private runtime then publishes it, and the script checks:
- every expected fact tagged with --ticket or an earlier ticket;
- every forbidden entity, relation and text value;
- completeness, once the case's highest-tagged ticket has landed.

Cases that cannot be materialized are skipped and reported, for example non-UTF-8
paths on APFS (README "Platform limits") or a missing corpus checkout.

Usage: python3 scripts/run_architecture_oracles.py --ticket SM06.0 [--corpus DIR]... [--case NAME] [--dump DIR]

--corpus may be given more than once; each case's checkout is looked up by name
in each directory, in order (SM26).

--dump writes each case's published document to DIR/<case>.json, for example to
check it with the Swift validator (ATLAS_ARCH_DIFF_DIR).
"""
import base64
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import test_runtime as runtime  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
FIXTURES = ROOT / 'Runtime/fixtures/architecture'
COLLECTIONS = ('entities', 'relations', 'evidence', 'contexts', 'coverage', 'occurrences')


def ticket_key(ticket):
    """SM tickets in number order, then the AM sprint's (AM3 lands after SM27),
    then the N tickets (N7 after every AM)."""
    m = re.fullmatch(r'(SM|AM|N)(\d+)(?:\.(\d+))?', ticket)
    return ({'SM': 0, 'AM': 1, 'N': 2}[m.group(1)], int(m.group(2)), int(m.group(3) or 0))


def unpad(text):
    return base64.urlsafe_b64decode(text + '=' * (-len(text) % 4))


def git(path, *args, env=None):
    subprocess.run(['/usr/bin/git', '-C', str(path), *args], check=True, capture_output=True, env=env)


def materialize(case_dir, oracle, workdir, corpus):
    name = next((e['name'] for e in oracle['entities'] if e['kind'] == 'repository'),
                (oracle.get('corpus') or {}).get('name') or case_dir.name)
    repo = workdir / name
    if oracle.get('corpus'):
        if not corpus:
            return None, 'needs --corpus'
        name = oracle['corpus']['name']
        source = next((d / name for d in corpus if (d / name / '.git').exists()), None)
        if source is None:
            return None, f'corpus checkout {name} missing from {", ".join(map(str, corpus))}'
        subprocess.run(['/usr/bin/git', 'clone', '--quiet', '--no-checkout', str(source), str(repo)], check=True, capture_output=True)
        git(repo, '-c', 'advice.detachedHead=false', 'checkout', '--quiet', oracle['corpus']['commit'])
        return repo, None
    spec = json.loads((case_dir / oracle['synthetic']).read_text())
    repo.mkdir(parents=True)
    git(repo, 'init', '-q', '-b', 'main')
    gitlinks = []
    for entry in spec['entries']:
        raw = unpad(entry['path'])
        try:
            relative = raw.decode('utf-8')
        except UnicodeDecodeError:
            return None, 'non-UTF-8 path cannot be written to this volume'
        target = repo / relative
        if entry['type'] == 'gitlink':
            target.mkdir(parents=True, exist_ok=True)
            gitlinks.append((relative, entry['commit']))
            continue
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.exists() or target.is_symlink():
            return None, 'normalization-equivalent names collide on this volume'
        if entry['type'] == 'symlink':
            os.symlink(unpad(entry['target']), target)
        else:
            data = entry['content'].encode() if 'content' in entry else base64.b64decode(entry['content_base64'])
            target.write_bytes(data)
            if entry.get('executable'):
                target.chmod(0o755)
    git(repo, 'add', '-A')
    for path, commit in gitlinks:
        git(repo, 'update-index', '--add', '--cacheinfo', f'160000,{commit},{path}')
    git(repo, '-c', 'user.email=oracle@atlas.invalid', '-c', 'user.name=Oracle', 'commit', '-qm', 'oracle fixture', '--allow-empty')
    return repo, None


def publish(client, repo):
    project = client.call('project.add', {'path': str(repo)})['id']
    client.call('project.architecture.refresh', {'id': project})
    deadline = time.monotonic() + 180
    while time.monotonic() < deadline:
        state = client.call('project.architecture.read', {'id': project})
        if state['job']['state'] == 'failed':
            raise RuntimeError(f"analysis failed: {state['job'].get('reason')}")
        if state['job']['state'] == 'idle' and ('structure' in state or 'full' in state):
            break
        time.sleep(.1)
    else:
        raise RuntimeError('analysis did not finish')
    tiers = {}
    for tier in ('structure', 'full'):
        if tier not in state:
            continue
        header = state[tier]
        publication = dict(header)
        for name in COLLECTIONS:
            records, cursor = [], None
            while True:
                params = {'id': project, 'publication_id': header['publication_id'], 'collection': name}
                if cursor:
                    params['cursor'] = cursor
                page = client.call('project.architecture.records', params)
                records += page['records']
                cursor = page.get('next_cursor')
                if not cursor:
                    break
            publication[name] = records
        tiers[tier] = publication
    # P0.5: an adapter's caught panic still publishes a map; here it fails the case.
    failed = sorted({c['adapter'] for p in tiers.values() for c in p.get('coverage', [])
                     for n in c['notes'] if n['code'] == 'adapter_failed'})
    if failed and 'ATLAS_ARCHITECTURE_WORKER_HOOK' not in os.environ:
        raise RuntimeError(f"adapters stopped unexpectedly: {', '.join(failed)}")
    return tiers


class Matcher:
    def __init__(self, oracle, publication):
        self.oracle, self.p = oracle, publication
        self.entities = {e['id']: e for e in publication['entities']}
        self.containers = {r['target']: r['source'] for r in publication['relations'] if r['family'] == 'contains'}
        self.occurrence_parent = {(o['entity_id'], o['context_id']): o.get('parent_entity_id') for o in publication['occurrences']}
        self.contexts = {}
        for ctx in oracle.get('contexts', []):
            inputs = [base64.urlsafe_b64encode(i.encode()).decode().rstrip('=') for i in ctx['inputs']]
            found = [c['id'] for c in publication['contexts'] if c['kind'] == ctx['kind'] and c['inputs'] == inputs and c['profiles'] == ctx['profiles']]
            self.contexts[ctx['key']] = found[0] if len(found) == 1 else None
        self.keys = {e['key']: e for e in oracle['entities']}
        self.resolved = {}

    def parent_of(self, entity):
        if entity['id'] in self.containers:
            return self.containers[entity['id']]
        home = entity.get('context_id')
        return self.occurrence_parent.get((entity['id'], home)) if home else None

    def resolve(self, key):
        """The unique publication entity matching an oracle entity, or None."""
        if key in self.resolved:
            return self.resolved[key]
        self.resolved[key] = None
        spec = self.keys[key]
        home = self.contexts.get(spec['context']) if spec.get('context') else None
        if spec.get('context') and home is None:
            return None
        parent = self.resolve(spec['parent']) if spec.get('parent') else None
        if spec.get('parent') and parent is None:
            return None
        found = [e['id'] for e in self.p['entities']
                 if e['kind'] == spec['kind'] and e['name'] == spec['name'] and e.get('context_id') == home
                 and self.parent_of(e) == parent
                 and (('technology' not in spec) or (spec['technology'] is None and 'technology' not in e)
                      or (spec['technology'] is not None and e.get('technology', {}).get('id') == spec['technology']))]
        self.resolved[key] = found[0] if len(found) == 1 else None
        return self.resolved[key]

    def pattern(self, value):
        if value == '*':
            return lambda id_: True
        if isinstance(value, str):
            target = self.resolve(value)
            return lambda id_: id_ == target
        return lambda id_: self.entities[id_]['name'] == value['name'] and value.get('kind', self.entities[id_]['kind']) == self.entities[id_]['kind']


def check_case(case, oracle, tiers, ticket):
    failures = []
    publication = tiers.get('full' if oracle['scope'] == 'full' and 'full' in tiers else 'structure')
    if publication is None:
        return ['no publication']
    m = Matcher(oracle, publication)
    limit = ticket_key(ticket)
    due = lambda fact: ticket_key(fact['ticket']) <= limit
    occurrences = {(o['entity_id'], o['context_id']) for o in publication['occurrences']}
    expected_entities, expected_relations = set(), set()
    for spec in oracle['entities']:
        entity = m.resolve(spec['key'])
        if entity is not None:
            expected_entities.add(entity)
        if not due(spec):
            continue
        if entity is None:
            failures.append(f"missing entity {spec['key']} ({spec['kind']} {spec['name']!r})")
            continue
        record = m.entities[entity]
        if 'unresolved' in spec and record.get('unresolved') != spec['unresolved']:
            failures.append(f"entity {spec['key']}: unresolved {record.get('unresolved')!r}, expected {spec['unresolved']!r}")
        for context in spec.get('occurs_in', []):
            resolved = m.contexts.get(context)
            if resolved is None or (entity, resolved) not in occurrences:
                failures.append(f"entity {spec['key']}: no occurrence in context {context}")
    for rel in oracle.get('relations', []):
        source, target = m.resolve(rel['source']), m.resolve(rel['target'])
        context = m.contexts.get(rel['context']) if rel.get('context') else None
        conditions = sorted(json.dumps(c, sort_keys=True) for c in rel['conditions'])
        found = [r for r in publication['relations'] if r['family'] == rel['family'] and r['source'] == source and r['target'] == target
                 and r.get('context_id') == context and ('label' not in rel or r.get('label') == rel['label'])
                 and ('protocol' not in rel or r.get('protocol') == rel['protocol'])
                 and sorted(json.dumps(c, sort_keys=True) for c in r['conditions']) == conditions]
        if source is not None and target is not None and (context is not None or not rel.get('context')):
            expected_relations.update(r['id'] for r in found)
        if due(rel) and (source is None or target is None or not found):
            failures.append(f"missing relation {rel['family']} {rel['source']} -> {rel['target']}")
    for note in oracle.get('coverage', []):
        if not due(note):
            continue
        subject = m.resolve(note['subject'])
        if subject is None:
            failures.append(f"coverage note {note['code']}: subject {note['subject']} is not in the publication")
            continue
        hits = [n for c in publication['coverage'] for n in c['notes']
                if n['code'] == note['code'] and (n.get('subject_id') == subject or (c['entity_id'] == subject and 'subject_id' not in n))]
        if not hits:
            failures.append(f"missing coverage note {note['code']} on {note['subject']}")
    forbidden = oracle.get('forbidden', {})
    for f in forbidden.get('entities', []):
        context = m.contexts.get(f['context']) if f.get('context') else None
        if f.get('context') and context is None:
            continue  # nothing can be homed in a context the publication lacks
        for e in publication['entities']:
            if e['name'] == f['name'] and f.get('kind', e['kind']) == e['kind'] and (not f.get('context') or e.get('context_id') == context):
                failures.append(f"forbidden entity {e['kind']} {e['name']!r}: {f['reason'][:80]}")
    for f in forbidden.get('relations', []):
        source, target = m.pattern(f['source']), m.pattern(f['target'])
        context = m.contexts.get(f['context']) if f.get('context') else None
        if f.get('context') and context is None:
            continue
        for r in publication['relations']:
            if (f['families'] == ['*'] or r['family'] in f['families']) and source(r['source']) and target(r['target']) \
                    and (not f.get('context') or r.get('context_id') == context):
                failures.append(f"forbidden relation {r['family']} {r['source']} -> {r['target']}: {f['reason'][:80]}")
    text = json.dumps(publication, ensure_ascii=False)
    for f in forbidden.get('text', []):
        if f['value'] in text:
            failures.append(f"forbidden text {f['value']!r} appears")
    last = max([ticket_key(x['ticket']) for x in oracle['entities'] + oracle.get('relations', []) + oracle.get('coverage', [])] or [(0, 0, 0)])
    if last <= limit:
        failures += completeness(oracle, publication, m, expected_entities, expected_relations)
    return failures


def completeness(oracle, publication, m, expected_entities, expected_relations):
    """README "Completeness": exhaustive kinds, families and contexts within reach."""
    failures = []
    complete = oracle.get('complete', {})
    listed = {m.contexts.get(c['key']) for c in oracle.get('contexts', [])} - {None}
    elsewhere = {m.contexts.get(c['key']) for c in oracle.get('contexts', []) if c.get('elsewhere')} - {None}
    homes = {e['id']: e.get('context_id') for e in publication['entities']}
    # `contexts: false` restricts reach to the listed contexts. `true` additionally
    # makes the context list exhaustive. Unset reaches the whole publication.
    if complete.get('contexts') is False:
        entity_reach = lambda e: e.get('context_id') in listed
        relation_reach = lambda r: r.get('context_id') in listed
    else:
        if complete.get('contexts') is True:
            for ctx in publication['contexts']:
                if ctx['id'] not in listed:
                    failures.append(f"unexpected context {ctx['kind']} {ctx['name']!r} (contexts are complete)")
        entity_reach = lambda e: e.get('context_id') not in elsewhere
        relation_reach = lambda r: r.get('context_id') not in elsewhere and homes.get(r['source']) not in elsewhere and homes.get(r['target']) not in elsewhere
    for kind in complete.get('kinds', []):
        for e in publication['entities']:
            if e['kind'] == kind and entity_reach(e) and e['id'] not in expected_entities:
                failures.append(f"unexpected {kind} {e['name']!r} (kind is complete)")
    for family in complete.get('families', []):
        for r in publication['relations']:
            if r['family'] == family and relation_reach(r) and r['id'] not in expected_relations:
                failures.append(f"unexpected {family} relation {r['source']} -> {r['target']} (family is complete)")
    return failures


def main():
    args = sys.argv[1:]
    ticket = args[args.index('--ticket') + 1] if '--ticket' in args else 'SM06.0'
    corpus = [pathlib.Path(args[i + 1]) for i, a in enumerate(args) if a == '--corpus']
    only = args[args.index('--case') + 1] if '--case' in args else None
    dump = pathlib.Path(args[args.index('--dump') + 1]) if '--dump' in args else None
    cases = sorted(p.parent for p in FIXTURES.rglob('expected.json'))
    if only:
        cases = [c for c in cases if str(c.relative_to(FIXTURES)) == only]
    failed = skipped = passed = 0
    with tempfile.TemporaryDirectory(prefix='atlas-oracles-') as temp:
        temp = pathlib.Path(temp)
        client = runtime.Client(temp / 'state')
        client.call('hello')
        try:
            for index, case_dir in enumerate(cases):
                case = str(case_dir.relative_to(FIXTURES))
                oracle = json.loads((case_dir / 'expected.json').read_text())
                repo, reason = materialize(case_dir, oracle, temp / f'repo{index}', corpus)
                if repo is None:
                    print(f'SKIP {case}: {reason}')
                    skipped += 1
                    continue
                try:
                    tiers = publish(client, repo)
                    if dump is not None:
                        for tier, header in tiers.items():
                            stored = temp / 'state' / 'architecture-v1' / header['project_id'] / 'publications' / f"{header['generation']}.{tier}.json"
                            body = stored.read_bytes().split(b'\n', 1)[1]
                            dump.mkdir(parents=True, exist_ok=True)
                            (dump / f"{case.replace('/', '-')}.{tier}.json").write_bytes(body)
                    failures = check_case(case, oracle, tiers, ticket)
                except Exception as error:  # report and continue with the next case
                    failures = [f'error: {error}']
                if failures:
                    failed += 1
                    print(f'FAIL {case}')
                    for failure in failures[:40]:
                        print(f'  - {failure}')
                    if len(failures) > 40:
                        print(f'  ... {len(failures) - 40} more')
                else:
                    passed += 1
                    print(f'PASS {case}')
        finally:
            client.close()
    print(f'{passed} passed, {failed} failed, {skipped} skipped (facts through {ticket})')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
