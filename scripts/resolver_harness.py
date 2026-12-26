#!/usr/bin/env python3
"""The resolver suites' shared case: a disposable Git repository whose files the import
resolvers read through Runtime/syntax/examples/resolve_folder.rs. No runtime starts, and
nothing of the repository runs."""
import base64
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

import test_runtime

ROOT = Path(__file__).resolve().parents[1]
PROJECT = 'fixture'
_resolver = None


def resolver():
    """The program, built when its sources changed (Cargo decides)."""
    global _resolver
    if _resolver is None:
        subprocess.run(['cargo', 'build', '--locked', '--quiet', '--manifest-path', str(ROOT / 'Runtime/Cargo.toml'),
                        '-p', 'atlas-syntax', '--example', 'resolve_folder'], check=True)
        target = Path(os.environ.get('CARGO_TARGET_DIR', ROOT / 'Runtime/target'))
        _resolver = target / 'debug/examples/resolve_folder'
    return _resolver


class ResolverCase(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix='atlas-resolver-', dir=os.environ.get('ATLAS_TEST_TMPDIR'))
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.repo = self.root / 'repo'
        self.repo.mkdir()
        self.git('init', '-q', '-b', 'main')
        self.git('config', 'user.email', 'atlas-tests@example.invalid')
        self.git('config', 'user.name', 'Atlas Tests')
        (self.repo / 'README.md').write_text('fixture\n')
        self.git('add', '.')
        self.git('commit', '-qm', 'initial')

    git = test_runtime.RuntimeTests.git

    def write(self, path, content):
        file = self.repo / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(content if isinstance(content, bytes) else content.encode())
        return file

    def file_id(self, path):
        raw = path if isinstance(path, bytes) else path.encode()
        return f'file:{PROJECT}:' + base64.urlsafe_b64encode(raw).decode().rstrip('=')

    @staticmethod
    def area_id(folder):
        return f'dir:{PROJECT}:' + base64.urlsafe_b64encode(folder.encode()).decode().rstrip('=')

    def paths(self):
        """The files Noon reads: tracked or not, never ignored or deleted ones."""
        def listed(*arguments):
            out = subprocess.check_output(['git', '-C', str(self.repo), 'ls-files', '-z', *arguments])
            return {path for path in out.split(b'\0') if path}
        return sorted(listed('--cached', '--others', '--exclude-standard') - listed('--deleted'))

    def resolve(self):
        """Every resolver's answer as one: `edges` (each with its `evidence`), the
        `diagnostics`, and the `coverage` of what they support."""
        paths = self.paths()
        out = subprocess.run([str(resolver()), str(self.repo), PROJECT], input=b''.join(p + b'\0' for p in paths),
                             stdout=subprocess.PIPE, check=True, timeout=60).stdout
        web, *others = json.loads(out)
        coverage, diagnostics = web['coverage'], web['diagnostics']
        if any(answer['coverage'] != 'inventory_only' for answer in others):
            coverage = 'partial'
            diagnostics = [d for d in diagnostics if d['code'] != 'dependency_analysis_unavailable']
        edges = [dict(edge, evidence=answer['evidence'].get(edge['id'], []))
                 for answer in (web, *others) for edge in answer['edges']]
        for answer in others:
            diagnostics = diagnostics + answer['diagnostics']
        return dict(coverage=coverage, diagnostics=diagnostics, edges=sorted(edges, key=lambda e: e['id']), file_count=len(paths))

    def records(self, found):
        for edge in found['edges']:
            self.assertEqual(edge['evidence_count'], len(edge['evidence']))
        return [dict(record, edge_kind=edge['kind']) for edge in found['edges'] for record in edge['evidence']]

    def codes(self, found):
        return {d['code'] for d in found['diagnostics']}
