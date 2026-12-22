#!/usr/bin/env python3
"""Writes THIRD_PARTY_NOTICES.md: the license notices of what the Atlas app ships.

- The Rust runtimes: every crate the Mac and two bundled Linux helpers link,
  from the union of their locked target graphs (normal dependencies only; build
  scripts and dev dependencies do not ship), with each crate's own license and
  notice files. The same for Noon for iPhone's gateway (noon-phone/link, the
  `noon-phone-gateway` the app embeds, with its `portmapper` feature).
- SwiftTerm (vendored in Terminal/vendor/SwiftTerm) and ELK (the layout
  helper's bundled elkjs, with its NOTICE).
- Sparkle (the updater framework, by SwiftPM): its license file is copied in
  scripts/third-party/Sparkle; the version comes from the app's Package.resolved.
- musl, statically linked into the Linux helpers: its complete toolchain
  COPYRIGHT and provenance are retained in scripts/third-party/musl.
- Rust's standard library, inside every Rust program and so in both apps: its
  notices, kept in scripts/third-party/rust, which no crate graph names.

Identical license texts are printed once, listing every component that uses
them. The iPhone app's own list (its noon-link for iOS, SwiftTerm and
Rust's standard library) is noon-phone/NoonPhone/Licenses.json, which its Licenses screen reads.
`--check` exits 1 when a committed file is out of date; with `--release` also when
`rustc` isn't the version whose standard library notices are kept.

    scripts/generate-notices.py [--check] [--release]
"""
import hashlib
import json
import re
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
OUTPUT = ROOT / 'THIRD_PARTY_NOTICES.md'
PHONE_OUTPUT = ROOT / 'noon-phone/NoonPhone/Licenses.json'
RUST_TARGETS = ('aarch64-apple-darwin', 'x86_64-unknown-linux-musl',
                'aarch64-unknown-linux-musl')
# Each Rust graph the app ships: its manifest folder, its targets, its features.
RUST_GRAPHS = (
    ('Runtime', RUST_TARGETS, ()),
    ('noon-phone/link', ('aarch64-apple-darwin',), ('--features', 'portmapper')),
)
PHONE_GRAPHS = (('noon-phone/link', ('aarch64-apple-ios',), ()),)
LICENSE_PREFIXES = ('license', 'licence', 'copying', 'notice', 'unlicense')
# License files below a crate's top level that apply to code compiled into the
# runtime, and those that do not (checked, so a new one is never missed).
NESTED = {
    'tree-sitter': ['src/unicode/LICENSE'],  # ICU's UTF-8/16 macros, compiled from lib.c
    'regex-syntax': ['src/unicode_tables/LICENSE-UNICODE'],  # the Unicode tables
    'libmimalloc-sys': ['c_src/mimalloc/v3/LICENSE'],  # the selected native allocator
    # The phone gateway's TLS: fiat-crypto's generated field arithmetic (compiled
    # from third_party/fiat) and the copy of once_cell ring compiles in.
    'ring': ['third_party/fiat/LICENSE', 'src/polyfill/once_cell/LICENSE-APACHE',
             'src/polyfill/once_cell/LICENSE-MIT'],
}
NOT_SHIPPED = {
    'libsqlite3-sys': ['sqlcipher/LICENSE'],  # SQLCipher is not built with the `bundled` feature
    'libmimalloc-sys': ['c_src/mimalloc/v2/LICENSE'],  # v2 feature is not selected (checked below)
    'tracing-core': ['src/spin/LICENSE'],  # its copy of spin compiles only without `std` (checked below)
}
MIT = """Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE."""


def linked(folder, target, features):
    """The crates a build links, as (name, version). `cargo metadata` also turns on what
    dev dependencies ask for, and so lists crates no build of the app contains."""
    tree = subprocess.check_output(['cargo', 'tree', '--locked', '--offline', '--target', target, '-e', 'normal',
                                    '--prefix', 'none', '--format', '{p}', *features], cwd=ROOT / folder, text=True)
    return {(name, version.removeprefix('v')) for name, version, *_ in (line.split() for line in tree.splitlines() if line)}


def rust_components(graphs=RUST_GRAPHS):
    packages, shipped = {}, set()
    for folder, target, features in ((f, t, x) for f, targets, x in graphs for t in targets):
        metadata = json.loads(subprocess.check_output(
            ['cargo', 'metadata', '--format-version', '1', '--locked', '--offline',
             '--filter-platform', target, *features], cwd=ROOT / folder))
        packages.update((p['id'], p) for p in metadata['packages'])
        nodes = {n['id']: n for n in metadata['resolve']['nodes']}
        # Traverse each target independently: a shared crate can have different
        # platform-specific children, so the union must not suppress a visit.
        target_shipped, stack = set(), [metadata['resolve']['root']]
        while stack:
            current = stack.pop()
            for dep in nodes[current]['deps']:
                if any(kind['kind'] is None for kind in dep['dep_kinds']) and dep['pkg'] not in target_shipped:
                    target_shipped.add(dep['pkg'])
                    stack.append(dep['pkg'])
        built = linked(folder, target, features)
        reached = {(packages[pid]['name'], packages[pid]['version']) for pid in target_shipped}
        root = packages[metadata['resolve']['root']]
        if built - reached - {(root['name'], root['version'])}:
            sys.exit(f'{folder} links crates its metadata does not reach: {sorted(built - reached)}')
        target_shipped = {pid for pid in target_shipped if (packages[pid]['name'], packages[pid]['version']) in built}
        for pid in target_shipped:
            if packages[pid]['name'] == 'libmimalloc-sys' and 'v2' in nodes[pid]['features']:
                sys.exit('mimalloc v2 is selected: update its NESTED/NOT_SHIPPED notice classification')
            if packages[pid]['name'] == 'tracing-core' and 'std' not in nodes[pid]['features']:
                sys.exit('tracing-core is built without std: its src/spin is shipped; update NOT_SHIPPED')
        shipped.update(target_shipped)
    components = []
    for pid in shipped:
        package = packages[pid]
        # EN1: the workspace's own crates (`atlas-syntax`) are Noon's code,
        # not third-party components; their dependencies are listed.
        if package.get('source') is None:
            continue
        directory = Path(package['manifest_path']).parent
        files = sorted(f for f in directory.iterdir()
                       if f.is_file() and f.name.lower().startswith(LICENSE_PREFIXES))
        nested = [directory / p for p in NESTED.get(package['name'], [])]
        unknown = sorted(str(f.relative_to(directory)) for f in directory.rglob('*')
                         if f.is_file() and f.parent != directory and 'node_modules' not in f.parts
                         and f.name.lower().startswith(LICENSE_PREFIXES)
                         and str(f.relative_to(directory)) not in NESTED.get(package['name'], []) + NOT_SHIPPED.get(package['name'], []))
        if unknown:
            sys.exit(f"{package['name']} {package['version']} has nested license files {unknown}: add them to NESTED or NOT_SHIPPED")
        files += nested
        components.append({'name': package['name'], 'version': package['version'],
                           'license': package.get('license') or 'see its license file',
                           'source': package.get('repository') or '', 'files': files,
                           'authors': ', '.join(package.get('authors') or []) or f"the {package['name']} authors"})
    return components


def sparkle_version():
    """The Sparkle version the app project pins (its Package.resolved)."""
    resolved = json.loads((ROOT / 'atlas.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved').read_text())
    versions = [pin['state']['version'] for pin in resolved['pins'] if pin['identity'] == 'sparkle']
    if len(versions) != 1:
        sys.exit('Package.resolved does not pin Sparkle exactly once')
    return versions[0]


def swift_components():
    swiftterm = ROOT / 'Terminal/vendor/SwiftTerm'
    elk = ROOT / 'Atlas/Resources/elk'
    return [
        # The license file of Sparkle's release, copied from the resolved package (trailing spaces removed); it also
        # carries the notices of the code Sparkle includes (bsdiff, sais-lite, ed25519, ...).
        {'name': 'Sparkle', 'version': sparkle_version(), 'license': 'MIT (with the notices in its license file)',
         'source': 'https://github.com/sparkle-project/Sparkle', 'files': [ROOT / 'scripts/third-party/Sparkle/LICENSE']},
        {'name': 'SwiftTerm', 'version': 'vendored (see Terminal/vendor/SwiftTerm/provenance)', 'license': 'MIT',
         'source': 'https://github.com/migueldeicaza/SwiftTerm', 'files': [swiftterm / 'LICENSE']},
        {'name': 'elkjs (Eclipse Layout Kernel)', 'version': '0.12.0', 'license': 'EPL-2.0',
         'source': 'https://github.com/kieler/elkjs', 'files': [elk / 'NOTICE.md', elk / 'LICENSE.md']},
    ]


def rust_library():
    folder = ROOT / 'scripts/third-party/rust'
    version = (folder / 'VERSION').read_text().strip()
    installed = subprocess.check_output(['rustc', '--version'], text=True).split()[1]
    if installed != version:
        said = (f"rustc is {installed}, the standard library's notices are of {version}: "
                'before a release, run scripts/third-party/rust/make-copyright.py')
        if '--release' in sys.argv:
            sys.exit(said)
        print(said, file=sys.stderr)
    return {'name': 'Rust standard library', 'version': version,
            'license': 'Apache-2.0 OR MIT, with the notices in its text',
            'source': 'https://github.com/rust-lang/rust', 'files': [folder / 'COPYRIGHT']}


def toolchain_components():
    return [
        rust_library(),
        {'name': 'musl libc', 'version': 'toolchain-provided (Linux helpers)',
         'license': 'MIT and included component notices',
         'source': 'https://git.musl-libc.org/cgit/musl/tree/COPYRIGHT',
         'files': [ROOT / 'scripts/third-party/musl/COPYRIGHT']},
    ]


def render():
    components = sorted(swift_components() + rust_components() + toolchain_components(),
                        key=lambda c: (c['name'].lower(), c['version']))
    lines = ['# Third-party notices', '',
             'Noon includes the following open-source components. Each is listed with its',
             'license, followed by the license and notice texts its authors ship. Identical',
             'texts are printed once, with every component that uses them.', '',
             '| Component | Version | License |', '| --- | --- | --- |']
    lines += [f"| {c['name']} | {c['version']} | {c['license']} |" for c in components]
    texts, users, missing = {}, {}, []
    for c in components:
        if not c['files']:
            missing.append(c)
        for f in c['files']:
            text = f.read_text(encoding='utf-8', errors='replace').strip()
            key = hashlib.sha256(text.encode()).hexdigest()
            texts.setdefault(key, (f.name, text))
            users.setdefault(key, []).append(f"{c['name']} {c['version']}")
    if missing:
        lines += ['', '## Components without a license file in their package', '',
                  'These packages declare their license in their manifest only. Noon uses',
                  'them under the MIT license (one of the options where several are offered),',
                  'whose text follows with the copyright holders their manifests name.']
        for c in missing:
            if not re.search(r'\bMIT\b(?!-)', c['license']):
                sys.exit(f"{c['name']} {c['version']} ({c['license']}) has no license file and does not offer MIT")
            lines += ['', f"### {c['name']} {c['version']} ({c['license']})", '', '```text',
                      f"MIT License\n\nCopyright (c) {c['authors']}\n\n{MIT}", '```']
    lines += ['', '## License and notice texts']
    for key in sorted(texts, key=lambda k: (texts[k][0].lower(), users[k][0].lower())):
        name, text = texts[key]
        lines += ['', f'### {name}', '', 'Used by: ' + ', '.join(users[key]) + '.', '', '```text', text, '```']
    return '\n'.join(lines) + '\n'


def render_phone():
    """The iPhone app's components, each with the indexes of its texts."""
    swiftterm = [c for c in swift_components() if c['name'] == 'SwiftTerm']
    texts, components = [], []
    for c in sorted([*swiftterm, rust_library(), *rust_components(PHONE_GRAPHS)], key=lambda c: (c['name'].lower(), c['version'])):
        # The standard library's notices are long: a text for each of their parts.
        own = [part.strip() for f in c['files']
               for part in re.split(r'^={72}$', f.read_text(encoding='utf-8', errors='replace'), flags=re.M)]
        if not own:
            if not re.search(r'\bMIT\b(?!-)', c['license']):
                sys.exit(f"{c['name']} {c['version']} ({c['license']}) has no license file and does not offer MIT")
            own = [f"MIT License\n\nCopyright (c) {c['authors']}\n\n{MIT}"]
        texts += [t for t in dict.fromkeys(own) if t not in texts]
        components.append({'name': c['name'], 'version': c['version'].split(' (')[0], 'license': c['license'],
                           'texts': [texts.index(t) for t in dict.fromkeys(own)]})
    return json.dumps({'components': components, 'texts': texts}, indent=1, ensure_ascii=False) + '\n'


def main():
    stale = []
    for output, content in ((OUTPUT, render()), (PHONE_OUTPUT, render_phone())):
        name = output.relative_to(ROOT)
        if '--check' not in sys.argv:
            output.write_text(content)
            print(f'wrote {name}')
        elif not output.exists() or output.read_text() != content:
            stale.append(name)
            print(f'{name} is out of date; run scripts/generate-notices.py', file=sys.stderr)
        else:
            print(f'{name} is current')
    sys.exit(1 if stale else 0)


if __name__ == '__main__':
    main()
