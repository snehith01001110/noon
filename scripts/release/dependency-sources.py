#!/usr/bin/env python3
"""Keep the locked source inputs alongside a signed Mac candidate."""
import argparse
import base64
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory
from urllib.request import urlopen

LOCK_FOLDERS = ('Runtime', 'noon-phone/link', 'noon-phone/push')
SWIFT_LOCK = 'atlas.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'
ELK_NOTICE = 'Atlas/Resources/elk/NOTICE.md'


def git_text(root, *arguments):
    return subprocess.check_output(['git', '-C', root, *arguments], text=True).strip()


def git_archive(root, commit, output, *paths):
    with output.open('wb') as archive:
        subprocess.run(['git', '-C', root, 'archive', '--format=tar.gz', commit, '--', *paths],
                       stdout=archive, check=True)


def cargo_sources(source, folder):
    config = subprocess.check_output([
        'cargo', 'vendor', '--locked', '--versioned-dirs', '--manifest-path', 'Runtime/Cargo.toml',
        '--sync', 'noon-phone/link/Cargo.toml', '--sync', 'noon-phone/push/Cargo.toml', folder / 'cargo',
    ], cwd=source, text=True)
    config = re.sub(r'^directory\s*=.*$', 'directory = "cargo"', config, flags=re.M)
    (folder / 'cargo-sources.toml').write_text(config)
    for lock_folder in LOCK_FOLDERS:
        target = folder / 'locks' / lock_folder / 'Cargo.lock'
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source / lock_folder / 'Cargo.lock', target)


def archive_revision(repository, revision, output):
    if not re.fullmatch(r'[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+', repository):
        raise ValueError(f'Invalid dependency source repository {repository!r}')
    if not re.fullmatch(r'[0-9a-f]{40}', revision):
        raise ValueError(f'Invalid dependency source commit for {repository}')
    with TemporaryDirectory(prefix='.source-git-', dir=output.parent) as checkout:
        subprocess.run(['git', 'init', '-q', '--bare', checkout], check=True)
        subprocess.run(['git', '-C', checkout, 'fetch', '-q', '--depth=1',
                        f'https://github.com/{repository}.git', revision], check=True)
        if git_text(checkout, 'rev-parse', 'FETCH_HEAD') != revision:
            raise ValueError(f'{repository} did not resolve to its reviewed commit')
        git_archive(checkout, revision, output)


def elk_sources(source, folder):
    notice = (source / ELK_NOTICE).read_text()
    version = re.search(r'\*\*elkjs (\d+\.\d+\.\d+)\*\*', notice)
    expected = re.search(r'integrity `sha512-([A-Za-z0-9+/=]+)`', notice)
    if version is None or expected is None:
        raise ValueError('ELK notice is missing its npm version or integrity digest')
    filename = f'elkjs-{version[1]}.tgz'
    with urlopen(f'https://registry.npmjs.org/elkjs/-/{filename}', timeout=30) as response:
        bundle = response.read()
    if hashlib.sha512(bundle).digest() != base64.b64decode(expected[1], validate=True):
        raise ValueError('ELK npm package did not match its recorded integrity digest')
    (folder / filename).write_bytes(bundle)
    external = json.loads((source / 'scripts/dependencies.json').read_text())['external']['elkjs']
    if external['source_version'] != version[1]:
        raise ValueError('The ELK source pins do not match the bundled version')
    for repository in ('kieler/elkjs', 'eclipse-elk/elk'):
        revision = external['source_revisions'][repository]
        archive = folder / f'{repository.split("/")[1]}-{revision}.tar.gz'
        archive_revision(repository, revision, archive)


def preserve(source, sparkle, output):
    head = git_text(source, 'rev-parse', 'HEAD')
    if git_text(source, 'status', '--porcelain'):
        raise ValueError('dependency sources need a clean candidate checkout')
    swift_lock = source / SWIFT_LOCK
    pin = next(p for p in json.loads(swift_lock.read_text())['pins'] if p['identity'] == 'sparkle')
    revision = pin['state']['revision']
    if git_text(sparkle, 'rev-parse', 'HEAD') != revision:
        raise ValueError('Sparkle source checkout does not match Package.resolved')

    with TemporaryDirectory(prefix='.dependency-sources-', dir=output) as temporary:
        staging = Path(temporary)
        folder = staging / 'sources'
        folder.mkdir()
        cargo_sources(source, folder)
        git_archive(source, head, folder / 'vendored.tar.gz', 'Terminal/vendor/SwiftTerm', 'Atlas/Resources/elk')
        git_archive(sparkle, revision, folder / 'Sparkle.tar.gz')
        elk_sources(source, folder)
        shutil.copyfile(swift_lock, folder / 'locks/Package.resolved')
        for report in ('THIRD_PARTY_NOTICES.md', 'scripts/dependencies.json'):
            shutil.copyfile(source / report, folder / Path(report).name)
        (folder / 'candidate-commit.txt').write_text(head + '\n')
        archive = staging / 'dependency-sources.tar.gz'
        with tarfile.open(archive, 'w:gz') as packaged:
            packaged.add(folder, arcname='dependency-sources')
        saved = output / archive.name
        os.replace(archive, saved)
    return saved


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, required=True, help='Clean candidate worktree')
    parser.add_argument('--sparkle', type=Path, required=True, help='Xcode’s Sparkle source checkout')
    parser.add_argument('--out', type=Path, required=True, help='Existing candidate output directory')
    options = parser.parse_args()
    try:
        saved = preserve(options.source.resolve(), options.sparkle.resolve(), options.out.resolve())
    except (OSError, ValueError, KeyError, StopIteration, subprocess.CalledProcessError) as error:
        print(f'Could not preserve the locked dependency sources: {error}', file=sys.stderr)
        return 1
    print(f'Kept {saved.name} ({saved.stat().st_size:,} bytes)')
    return 0


if __name__ == '__main__':
    sys.exit(main())
