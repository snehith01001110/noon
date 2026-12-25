"""Cargo's locked, offline package and linked dependency graphs."""
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parent.parent
RUST_TARGETS = ('aarch64-apple-darwin', 'x86_64-unknown-linux-musl',
                'aarch64-unknown-linux-musl')
# Each Rust graph the app ships: its manifest folder, its targets, its features.
RUST_GRAPHS = (
    ('Runtime', RUST_TARGETS, ()),
    ('noon-phone/link', ('aarch64-apple-darwin',), ('--features', 'portmapper')),
)
PHONE_GRAPHS = (('noon-phone/link', ('aarch64-apple-ios',), ()),)

def linked(folder, target, features):
    """The crates a build links, as (name, version). `cargo metadata` also turns on what
    dev dependencies ask for, and so lists crates no build of the app contains."""
    tree = subprocess.check_output(['cargo', 'tree', '--locked', '--offline', '--target', target, '-e', 'normal',
                                    '--prefix', 'none', '--format', '{p}', *features], cwd=ROOT / folder, text=True)
    return {(name, version.removeprefix('v')) for name, version, *_ in (line.split() for line in tree.splitlines() if line)}


def manifest_metadata(folder, *options):
    return json.loads(subprocess.check_output(
        ['cargo', 'metadata', '--format-version', '1', '--locked', '--offline', *options],
        cwd=ROOT / folder))


def shipped_graph(folder, target, features):
    """Package records for the normal dependencies linked on one target."""
    metadata = manifest_metadata(folder, '--filter-platform', target, *features)
    packages = {package['id']: package for package in metadata['packages']}
    nodes = {node['id']: node for node in metadata['resolve']['nodes']}
    root_id = metadata['resolve']['root']
    reached, stack = set(), [root_id]
    while stack:
        for dep in nodes[stack.pop()]['deps']:
            if any(kind['kind'] is None for kind in dep['dep_kinds']) and dep['pkg'] not in reached:
                reached.add(dep['pkg'])
                stack.append(dep['pkg'])
    built = linked(folder, target, features)
    keys = {(packages[pid]['name'], packages[pid]['version']) for pid in reached | {root_id}}
    if built - keys:
        raise ValueError(f'{folder} links crates its metadata does not reach: {sorted(built - keys)}')
    return {pid: (packages[pid], nodes[pid]['features']) for pid in reached
            if (packages[pid]['name'], packages[pid]['version']) in built}


