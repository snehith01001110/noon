#!/usr/bin/env python3
"""SM27: a disposable Git repository of N small source files, for measuring how
the map's file listing and inventory scale (50,000, 100,000, 250,000 files).

    architecture_scale_fixture.py N OUT [BYTES]

BYTES (default about 200) pads each source file with a comment, for a
text-heavy repository.

Files are Python modules and TypeScript files of about 200 bytes, in packages of
1,000 files, each package with a pyproject.toml or package.json, and one
module importing its neighbour so the import lenses have work. Deterministic:
the same N gives the same tree."""
import os
import pathlib
import subprocess
import sys


def main():
    count, out = int(sys.argv[1]), pathlib.Path(sys.argv[2])
    pad = max(0, int(sys.argv[3]) - 200) if len(sys.argv) > 3 else 0
    out.mkdir(parents=True, exist_ok=False)
    per = 1000
    written = 0
    package = 0
    while written < count:
        python = package % 2 == 0
        root = out / 'packages' / f'p{package:04d}'
        source = root / ('src' if python else 'lib')
        source.mkdir(parents=True)
        if python:
            (root / 'pyproject.toml').write_text(f'[project]\nname = "p{package:04d}"\nversion = "0.1.0"\n\n[build-system]\nrequires = ["hatchling"]\nbuild-backend = "hatchling.build"\n')
        else:
            (root / 'package.json').write_text(f'{{"name": "p{package:04d}", "version": "0.1.0", "main": "lib/m0000.ts"}}\n')
        written += 1
        for index in range(min(per - 1, count - written)):
            group = source / f'g{index // 100:02d}'
            group.mkdir(exist_ok=True)
            if python:
                body = f'"""Module {index} of package {package}."""\nfrom . import m{max(index - 1, 0):04d} as previous\n\n\ndef value() -> int:\n    return {index}\n' + ('# ' + 'x' * 76 + '\n') * (pad // 80)
                (group / f'm{index:04d}.py').write_text(body)
                if not (group / '__init__.py').exists():
                    (group / '__init__.py').write_text('')
                    written += 1
            else:
                body = f'// Module {index} of package {package}.\nimport {{ value as previous }} from "./m{max(index - 1, 0):04d}";\n\nexport function value(): number {{\n  return {index};\n}}\n' + ('// ' + 'x' * 76 + '\n') * (pad // 80)
                (group / f'm{index:04d}.ts').write_text(body)
            written += 1
            if written >= count:
                break
        package += 1
    environment = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    run = lambda *args: subprocess.run(['/usr/bin/git', '-C', str(out), *args], check=True, env=environment, capture_output=True)
    run('init', '-q', '-b', 'main')
    run('add', '-A')
    run('-c', 'user.email=scale@atlas.invalid', '-c', 'user.name=Scale', 'commit', '-qm', f'{count} files')
    listed = subprocess.run(['/usr/bin/git', '-C', str(out), 'ls-files'], check=True, capture_output=True, env=environment).stdout.count(b'\n')
    print(f'{out}: {listed} files')


if __name__ == '__main__':
    main()
