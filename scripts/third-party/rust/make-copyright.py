#!/usr/bin/env python3
"""Writes COPYRIGHT beside this file: the notices of Rust's standard library as Noon's
programs link it, for the installed `rustc` (README.md). It reads the toolchain's own
sources (the `rust-src` component) and downloads the few crates compiled into the
library, each checked against the SHA-256 in the library's Cargo.lock.

    scripts/third-party/rust/make-copyright.py
"""
import hashlib
import io
from pathlib import Path
import subprocess
import tarfile
import tomllib
import urllib.request

HERE = Path(__file__).resolve().parent
# std's dependencies on macOS, iOS and Linux (musl); the rest of its Cargo.lock is for
# other systems, tests or build scripts.
CRATES = ('addr2line', 'adler2', 'cfg-if', 'foldhash', 'gimli', 'hashbrown', 'libc', 'memchr',
          'miniz_oxide', 'object', 'rustc-demangle')


def main():
    version = subprocess.check_output(['rustc', '--version'], text=True).split()[1]
    sysroot = Path(subprocess.check_output(['rustc', '--print', 'sysroot'], text=True).strip())
    library = sysroot / 'lib/rustlib/src/rust/library'
    licenses = sysroot / 'share/doc/rust/licenses'
    parts = [
        ('The Rust standard library (std, core, alloc and the crates in its source tree)\n'
         'Copyright (c) The Rust Project Developers (see https://thanks.rust-lang.org)\n'
         'Licensed under Apache-2.0 OR MIT. Except:\n'
         '- library/backtrace: Copyright (c) 2014 Alex Crichton and The Rust Project Developers, Apache-2.0 OR MIT\n'
         '- library/std/src/sync/mpmc: Copyright (c) 2019 The Crossbeam Project Developers, Apache-2.0 OR MIT\n'
         '- library/core/src/unicode/unicode_data.rs: Copyright (c) 1991-2024 Unicode, Inc., Unicode-3.0',
         [licenses / 'MIT.txt', licenses / 'Apache-2.0.txt', licenses / 'Unicode-3.0.txt']),
        ('compiler-builtins and libm, in the same source tree',
         [library / 'compiler-builtins/LICENSE.txt', library / 'compiler-builtins/libm/LICENSE.txt']),
        ('LLVM libunwind, linked into the Linux helpers\nLicensed under Apache-2.0 WITH LLVM-exception',
         [sysroot / 'lib/rustlib/src/rust/src/llvm-project/libunwind/LICENSE.TXT']),
    ]
    locked = {p['name']: p for p in tomllib.loads((library / 'Cargo.lock').read_text())['package'] if 'checksum' in p}
    texts, lines = {}, [f"Notices of Rust {version}'s standard library, as linked into Noon's programs.",
                        'A license text that several parts share is printed once, at its first use.']

    def add(title, named):
        lines.extend(['', '=' * 72, title])
        for name, text in named:
            key = hashlib.sha256(' '.join(text.split()).encode()).hexdigest()
            if key in texts:
                lines.extend(['', f'{name}: the same text as {texts[key]}'])
            else:
                texts[key] = f"{name} of {title.splitlines()[0]}"
                lines.extend(['', f'--- {name}', '', text.strip()])

    for title, files in parts:
        add(title, [(f.name, f.read_text()) for f in files])
    for name in CRATES:
        crate = locked[name]
        url = f"https://static.crates.io/crates/{name}/{name}-{crate['version']}.crate"
        with urllib.request.urlopen(url, timeout=60) as reply:
            data = reply.read()
        if hashlib.sha256(data).hexdigest() != crate['checksum']:
            raise SystemExit(f'{url} is not the crate the library locks')
        named, declared = [], ''
        with tarfile.open(fileobj=io.BytesIO(data)) as archive:
            for member in sorted(archive.getmembers(), key=lambda m: m.name):
                path = member.name.split('/', 1)[-1]
                if '/' not in path and member.isfile() and path.lower().startswith(('license', 'copying', 'notice', 'unlicense')):
                    named.append((path, archive.extractfile(member).read().decode()))
                if path == 'Cargo.toml':
                    declared = tomllib.loads(archive.extractfile(member).read().decode())['package']['license']
        if not named:
            raise SystemExit(f"{name} {crate['version']} carries no license file")
        add(f"{name} {crate['version']}\nLicensed under {declared}", named)
    text = '\n'.join(line.rstrip() for line in '\n'.join(lines).splitlines()) + '\n'
    (HERE / 'COPYRIGHT').write_text(text)
    (HERE / 'VERSION').write_text(version + '\n')
    print(f'wrote the notices of Rust {version}: {len(text)} characters, {len(texts)} texts')


if __name__ == '__main__':
    main()
