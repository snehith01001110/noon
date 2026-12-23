#!/usr/bin/env python3
"""Verify the vendored library equals the pinned upstream plus the recorded patch."""
from pathlib import Path
import hashlib
import json
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / 'Terminal/vendor/SwiftTerm'
provenance = root / 'provenance'
manifest = json.loads((provenance / 'upstream-sha256.json').read_text())
patch = provenance / manifest['atlas_patch']
assert hashlib.sha256(patch.read_bytes()).hexdigest() == manifest['atlas_patch_sha256']
assert hashlib.sha256((provenance / 'Package.upstream.swift').read_bytes()).hexdigest() == manifest['upstream_manifest_sha256']
files = manifest['files']

def library(folder):
    return {str(p.relative_to(folder)) for p in (folder / 'Sources/SwiftTerm').rglob('*') if p.is_file()} | {'LICENSE'}

with tempfile.TemporaryDirectory(prefix='atlas-swiftterm-provenance-') as directory:
    restored = Path(directory)
    for name in library(root):
        target = restored / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes((root / name).read_bytes())
    subprocess.run(['git', 'apply', '--reverse', str(patch)], cwd=restored, check=True)
    # A file the patch adds is gone again here, so nothing unrecorded can be in the library.
    assert library(restored) == set(files), 'Unexpected added or removed upstream files'
    for name, expected in files.items():
        assert hashlib.sha256((restored / name).read_bytes()).hexdigest() == expected, name
print(f"SwiftTerm provenance: {len(files)} upstream library/license files match {manifest['version']} "
      'after reversing the recorded Atlas patch')
