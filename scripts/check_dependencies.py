#!/usr/bin/env python3
"""Check the reviewed dependency inventory against the locked offline graphs."""
import argparse
import json
import os
import re
import subprocess
import sys
import tomllib

from dependency_graph import ROOT, PHONE_GRAPHS, RUST_GRAPHS, manifest_metadata, shipped_graph

INVENTORY = ROOT / 'scripts/dependencies.json'
LOCK_FOLDERS = ('Runtime', 'noon-phone/link', 'noon-phone/push')
MANIFESTS = (*LOCK_FOLDERS, 'Runtime/syntax')
PROGRAMS = {
    'runtime': (RUST_GRAPHS[0],),
    'mac-phone-gateway': (RUST_GRAPHS[1],),
    'iphone-link': PHONE_GRAPHS,
    'push': (('noon-phone/push', ('x86_64-unknown-linux-gnu',), ()),),
}
REMOTE_RELEASE_TARGETS = ('x86_64-unknown-linux-musl', 'aarch64-unknown-linux-musl')
PHONE_RELEASE_TARGETS = ('aarch64-apple-ios', 'aarch64-apple-ios-sim')


def direct_dependencies(manifest):
    data = tomllib.loads((ROOT / manifest / 'Cargo.toml').read_text())
    sections = [data, *data.get('target', {}).values()]
    return {name for section in sections for kind in ('dependencies', 'dev-dependencies', 'build-dependencies')
            for name in section.get(kind, {})}


def installed_inventory():
    packages = [package for folder in LOCK_FOLDERS for package in manifest_metadata(folder)['packages']
                if package['source']]
    return {
        'licenses': sorted({package['license'] or 'license file' for package in packages}),
        'sources': sorted({package['source'] for package in packages}
                          | {package['source'] for folder in LOCK_FOLDERS
                             for package in tomllib.loads((ROOT / folder / 'Cargo.lock').read_text())['package']
                             if 'source' in package}),
        'counts': {
            name: len({pid for folder, targets, features in graphs for target in targets
                       for pid, (package, _) in shipped_graph(folder, target, features).items() if package['source']})
            for name, graphs in PROGRAMS.items()
        },
    }


def violations(reviewed, actual, direct):
    for field in ('licenses', 'sources'):
        for new in sorted(set(actual[field]) - set(reviewed[field])):
            yield f'Unreviewed {field[:-1]}: {new}'
    for program, count in actual['counts'].items():
        maximum = reviewed['limits'].get(program)
        if maximum is None or count > maximum:
            yield f'{program} links {count} external crates (reviewed limit: {maximum})'
    for manifest, names in direct.items():
        documented = reviewed['direct'].get(manifest, {})
        for name in sorted(names):
            if not documented.get(name, '').strip():
                yield f'{manifest}: give {name} a reason in scripts/dependencies.json'
        for name in sorted(documented.keys() - names):
            yield f'{manifest}: {name} is no longer a direct dependency; remove its entry'


def usage_violations(restrictions):
    for name, allowed in restrictions.items():
        crate = re.escape(name.replace('-', '_'))
        usage = re.compile(rf'\b{crate}\s*::|\b(?:extern\s+crate|use)\s+{crate}\b')
        for manifest in MANIFESTS:
            for source_dir in ('src', 'tests', 'examples', 'benches'):
                for path in (ROOT / manifest / source_dir).rglob('*.rs'):
                    relative = path.relative_to(ROOT).as_posix()
                    if relative not in allowed and usage.search(path.read_text()):
                        yield f'{relative}: {name} is allowed only in {", ".join(allowed)}'


def pin_violations():
    for path in sorted((ROOT / '.github/workflows').glob('*.y*ml')):
        for line in path.read_text().splitlines():
            match = re.match(r"^\s*(?:-\s*)?uses:\s*(['\"]?)([\w./@:-]+)\1(?:\s|$)", line)
            if match and not match[2].startswith('./') and not re.search(r'@(?:sha256:[a-f0-9]{64}|[a-f0-9]{40})$', match[2]):
                yield f'{path.relative_to(ROOT)}: pin {match[2]} to its full commit or image digest'
    sources = subprocess.check_output(['git', 'ls-files', '-z', '--', '*Dockerfile*'], cwd=ROOT)
    for name in sources.decode().strip('\0').split('\0'):
        if not name or not (ROOT / name).is_file():
            continue
        stages = {'scratch'}
        for line in (ROOT / name).read_text().splitlines():
            match = re.match(r'^FROM\s+(?:--platform=\S+\s+)?(\S+)(?:\s+AS\s+(\S+))?', line, re.I)
            if not match:
                continue
            image, stage = match.groups()
            if image not in stages and not re.search(r'@sha256:[a-f0-9]{64}$', image):
                yield f'{name}: pin {image} to its image digest'
            if stage:
                stages.add(stage)


def release_tool(source, *command):
    return subprocess.check_output(
        ['bash', '-ec', 'source "$1"; shift; exec "$@"', 'release-tools',
         str(source.resolve() / 'scripts/remote/tool-path.sh'), *command],
        cwd=source, text=True, timeout=10,
    ).strip()


def rust_target_problems(source, selector, version, targets):
    for target in targets:
        try:
            libdir = release_tool(source, 'rustc', *selector, '--print', 'target-libdir', '--target', target)
        except (OSError, subprocess.SubprocessError):
            yield f'Could not check Rust target {target} for toolchain {version}'
            continue
        # rustc prints the path even when the target libraries are missing.
        if not any(path.is_file() for path in (source / libdir).glob('libstd-*.rlib')):
            yield f'The release needs Rust target {target}: run rustup target add --toolchain {version} {target}'


def tool_problems(tools, source):
    override = os.environ.get('ATLAS_RUST_TOOLCHAIN')
    targets = PHONE_RELEASE_TARGETS if override else (*REMOTE_RELEASE_TARGETS, *PHONE_RELEASE_TARGETS)
    checks = [('rustc', (), '--version', targets), ('zig', (), 'version', ()),
              ('cargo-zigbuild', (), '--version', ())]
    if override:
        checks.append(('rustc', ('+' + override,), '--version', REMOTE_RELEASE_TARGETS))
    for name, selector, version_flag, targets in checks:
        wanted = tools[name]
        try:
            version = release_tool(source, name, *selector, version_flag)
        except (OSError, subprocess.SubprocessError):
            yield f'The release needs {name} {wanted}'
            continue
        found = re.search(r'\b\d+\.\d+\.\d+(?:[-+][\w.+-]+)?', version)
        if not found or found[0] != wanted:
            yield f'The release needs {name} {wanted}, found {version}'
        elif targets:
            yield from rust_target_problems(source, selector, override if selector else wanted, targets)


def prior_limits():
    for ref in ('main', 'origin/main'):
        base = subprocess.run(['git', 'merge-base', 'HEAD', ref], cwd=ROOT, capture_output=True, text=True)
        if base.returncode == 0:
            reference = f'{base.stdout.strip()}:scripts/dependencies.json'
            previous = subprocess.run(['git', 'show', reference], cwd=ROOT, capture_output=True, text=True)
            if previous.returncode == 0:
                return json.loads(previous.stdout)['limits']
    return {}


def external_violations(reviewed):
    resolved = json.loads((ROOT / 'atlas.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())
    swiftterm = json.loads((ROOT / 'Terminal/vendor/SwiftTerm/provenance/upstream-sha256.json').read_text())
    known = {identity.casefold() for identity in reviewed}
    for pin in resolved['pins']:
        if pin['identity'] not in known:
            yield f'Unreviewed Swift package: {pin["identity"]}'
    for name, source in [('Sparkle', next(pin['location'] for pin in resolved['pins'] if pin['identity'] == 'sparkle')),
                         ('SwiftTerm', swiftterm['url'])]:
        if reviewed.get(name, {}).get('source') != source:
            yield f'{name} has an unreviewed source: {source}'

def check():
    reviewed = json.loads(INVENTORY.read_text())
    actual = installed_inventory()
    direct = {manifest: direct_dependencies(manifest) for manifest in MANIFESTS}
    yield from violations(reviewed, actual, direct)
    yield from usage_violations(reviewed['restricted_usage'])
    yield from external_violations(reviewed['external'])
    yield from pin_violations()
    for program, previous in prior_limits().items():
        if reviewed['limits'].get(program, 0) > previous:
            yield f'{program}: dependency limit went up from {previous}'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--release-tools', action='store_true', help='Check Mac release tool versions and Rust targets')
    options = parser.parse_args()
    try:
        if options.release_tools:
            errors = list(tool_problems(json.loads(INVENTORY.read_text())['tools'], ROOT))
        else:
            errors = list(check())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        errors = [str(error)]
    for error in errors:
        print(error, file=sys.stderr)
    if not errors:
        print('Release tools match the recorded versions and have the required Rust targets' if options.release_tools
              else 'Dependency inventory matches the locked graphs')
    return bool(errors)


if __name__ == '__main__':
    sys.exit(main())
