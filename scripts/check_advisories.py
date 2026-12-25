#!/usr/bin/env python3
"""Fail on unaccepted advisories and withdrawn crate versions in Noon's locks."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import date, datetime, timezone
import json
import os
from pathlib import Path
import re
import sys
import subprocess
import tomllib
from urllib.request import HTTPRedirectHandler, Request, build_opener
from urllib.parse import urlsplit

from check_dependencies import INVENTORY, LOCK_FOLDERS, ROOT, tool_problems

REGISTRY = 'registry+https://github.com/rust-lang/crates.io-index'
STABLE_RELEASE = r'v?(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}'
ADVISORY_ROOTS = {
    'migueldeicaza/SwiftTerm': {'swiftterm'},
    'sparkle-project/Sparkle': {'sparkle'},
    'kieler/elkjs': {'elkjs'},
    'n0-computer/iroh': {'iroh', 'iroh-base', 'iroh-relay'},
}


class SameOrigin(HTTPRedirectHandler):
    """Keep any GitHub credential confined to the GitHub API origin."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        old, new = urlsplit(req.full_url), urlsplit(newurl)
        if (old.scheme, old.netloc) != (new.scheme, new.netloc):
            return None
        return super().redirect_request(req, fp, code, msg, headers, newurl)


HTTP = build_opener(SameOrigin())

def fetch(url, payload=None):
    headers = {'User-Agent': 'Noon dependency checks', 'Accept': 'application/json'}
    if url.startswith('https://api.github.com/'):
        headers['Accept'] = 'application/vnd.github+json'
        if token := os.environ.get('GH_TOKEN'):
            headers['Authorization'] = 'Bearer ' + token
    if payload is not None:
        headers['Content-Type'] = 'application/json'
        payload = json.dumps(payload).encode()
    with HTTP.open(Request(url, headers=headers, data=payload), timeout=20) as result:
        return result.read(), result.headers


def reader(commit):
    def read(path):
        if commit is None:
            return (ROOT / path).read_text()
        return subprocess.check_output(['git', 'show', f'{commit}:{path}'], cwd=ROOT, text=True)

    return read


def crates(read):
    return sorted({(package['name'], package['version'])
                   for folder in LOCK_FOLDERS
                   for package in tomllib.loads(read(f'{folder}/Cargo.lock'))['package']
                   if package.get('source') == REGISTRY})


def upstream_versions(read):
    sparkle = json.loads(read('atlas.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved'))
    swiftterm = json.loads(read('Terminal/vendor/SwiftTerm/provenance/upstream-sha256.json'))
    elk_notice = read('Atlas/Resources/elk/NOTICE.md')
    elk_version = re.search(r'\*\*elkjs (\d+\.\d+\.\d+)\*\*', elk_notice)
    if elk_version is None:
        raise ValueError('Cannot read the vendored elkjs version from its notice')
    return {'sparkle': {next(pin['state']['version'] for pin in sparkle['pins'] if pin['identity'] == 'sparkle')},
            'swiftterm': {swiftterm['version']}, 'elkjs': {elk_version[1]}}


def osv(packages):
    current = {}
    for start in range(0, len(packages), 100):
        batch = packages[start:start + 100]
        queries = [{'package': {'name': name, 'ecosystem': 'crates.io'}, 'version': version}
                   for name, version in batch]
        results = json.loads(fetch('https://api.osv.dev/v1/querybatch', {'queries': queries})[0])['results']
        for (name, version), entry in zip(batch, results, strict=True):
            if entry.get('next_page_token'):
                raise ValueError(f'OSV has additional results for {name} {version}; review the incomplete response')
            for item in entry.get('vulns', []):
                identifier = item['id']
                if identifier not in current:
                    details = json.loads(fetch(f'https://api.osv.dev/v1/vulns/{identifier}')[0])
                    current[identifier] = not details.get('withdrawn')
                if current[identifier]:
                    yield identifier, name, version, f'https://osv.dev/vulnerability/{identifier}'


def crate_index(name):
    prefix = {1: '1', 2: '2', 3: f'3/{name[:1]}'}.get(len(name), f'{name[:2]}/{name[2:4]}')
    data, _ = fetch(f'https://index.crates.io/{prefix}/{name}')
    return {row['vers']: row['yanked'] for row in map(json.loads, data.splitlines())}


def yanked(packages):
    names = sorted({name for name, _ in packages})
    with ThreadPoolExecutor(max_workers=10) as pool:
        index = dict(zip(names, pool.map(crate_index, names), strict=True))
    for name, version in packages:
        if index[name].get(version, True):
            yield 'withdrawn', name, version, f'https://crates.io/crates/{name}/{version}'


def semver(text):
    parts = re.fullmatch(r'v?(\d+)\.(\d+)\.(\d+)', text)
    if parts is None:
        raise ValueError(f'Cannot compare release version {text!r}')
    return tuple(map(int, parts.groups()))


def affects(version, expression):
    if expression.strip().casefold() in ('all', '*'):
        return True
    current = semver(version)
    comparison = {
        '<': lambda limit: current < limit, '<=': lambda limit: current <= limit,
        '>': lambda limit: current > limit, '>=': lambda limit: current >= limit,
        '=': lambda limit: current == limit,
    }
    terms = []
    for clause in expression.split(','):
        found = re.fullmatch(r'\s*(<=|>=|[<>=])?\s*(v?\d+\.\d+\.\d+)\s*', clause)
        if found is None:
            return None
        terms.append(found.groups())
    if all(operation in (None, '=') for operation, _ in terms):
        return any(current == semver(bound) for _, bound in terms)
    if not all(operation and operation != '=' for operation, _ in terms):
        return None
    return all(comparison[operation](semver(bound)) for operation, bound in terms)


def repository_advisories(repo):
    page = 1
    while True:
        raw, headers = fetch(f'https://api.github.com/repos/{repo}/security-advisories?per_page=100&page={page}')
        yield from json.loads(raw)
        if 'rel="next"' not in headers.get('Link', ''):
            return
        page += 1


def upstream(packages, read):
    versions = upstream_versions(read)
    rust_packages = ADVISORY_ROOTS['n0-computer/iroh']
    for name, version in packages:
        if name in rust_packages:
            versions.setdefault(name, set()).add(version)
    for repo, names in ADVISORY_ROOTS.items():
        for advisory in repository_advisories(repo):
            if advisory.get('state') != 'published' or advisory.get('withdrawn_at'):
                continue
            for vulnerability in advisory['vulnerabilities']:
                package = vulnerability['package']['name'].rsplit('/', 1)[-1].casefold()
                if package not in names:
                    # An omitted package in a single-component upstream is
                    # still a candidate and needs a range we can validate.
                    if package or len(names) != 1:
                        continue
                    package = next(iter(names))
                for version in versions.get(package, ()):
                    # Repository advisories give a free-text field. Only infer a
                    # fix from an exact listing of complete release versions.
                    fixes = [item.strip() for item in (vulnerability.get('patched_versions') or '').split(',')]
                    if all(re.fullmatch(STABLE_RELEASE, item) for item in fixes):
                        if version.removeprefix('v') in {item.removeprefix('v') for item in fixes}:
                            continue
                    if affects(version, vulnerability.get('vulnerable_version_range') or '') is not False:
                        yield advisory['ghsa_id'], package, version, advisory['html_url']


def exceptions(entries, today):
    accepted = set()
    for item in entries:
        key = (item['id'], item['name'], item['version'])
        if key in accepted or not item['reason'].strip() or date.fromisoformat(item['expires']) < today:
            raise ValueError(f'Duplicate, unexplained or expired advisory exception: {key[0]} {key[1]} {key[2]}')
        accepted.add(key)
    return accepted


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--commit', help='Read lockfiles and inventory from this Git commit')
    parser.add_argument('--mac-release-source', type=Path, help='Also check tools in this frozen Mac release worktree')
    options = parser.parse_args()
    read = reader(options.commit)
    try:
        reviewed = json.loads(read(INVENTORY.relative_to(ROOT).as_posix()))
        if options.mac_release_source and (problems := list(tool_problems(reviewed['tools'], options.mac_release_source))):
            print('\n'.join(problems), file=sys.stderr)
            return 1
        accepted = exceptions(reviewed.get('accepted_advisories', []), datetime.now(timezone.utc).date())
        packages = crates(read)
        findings = sorted(set(osv(packages)) | set(yanked(packages)) | set(upstream(packages, read)))
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f'Dependency advisory check incomplete: {error}', file=sys.stderr)
        return 1
    blocked = False
    for identifier, name, version, url in findings:
        accepted_here = (identifier, name, version) in accepted
        blocked |= not accepted_here
        print(f'{"Accepted" if accepted_here else "Review required"}: {name} {version} {identifier} {url}')
    if not findings:
        print('No advisories or withdrawn versions found')
    return int(blocked)


if __name__ == '__main__':
    sys.exit(main())
