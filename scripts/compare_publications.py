#!/usr/bin/env python3
"""Map publications before and after a change (N7; MD1 compared the same way).

`dump` publishes each repository with one runtime (`ATLAS_RUNTIME`, a private
data folder removed afterwards) and writes each tier's stored document, with
the project's random id replaced, to `<out>/<repo>.<tier>.json`. `compare`
says, per repository and tier, whether two dumps are byte-identical, and for
those that aren't, which collections and how many records differ.

    ATLAS_RUNTIME=<base runtime> compare_publications.py dump OUT_BASE REPO...
    ATLAS_RUNTIME=<new runtime>  compare_publications.py dump OUT_NEW REPO...
    compare_publications.py compare OUT_BASE OUT_NEW

Measurement only: no gate runs it. Exit 1 from `compare` when any differ."""
import json
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run_architecture_oracles as oracles  # noqa: E402
import test_runtime as runtime  # noqa: E402


def dump(out: Path, repos: list[Path]) -> int:
    out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='atlas-compare-') as temp:
        state = Path(temp) / 'state'
        client = runtime.Client(state)
        client.call('hello')
        try:
            for repo in repos:
                try:
                    tiers = oracles.publish(client, repo)
                except Exception as error:  # report and go on
                    print(f'ERROR {repo.name}: {error}')
                    continue
                for tier, header in tiers.items():
                    stored = state / 'architecture-v1' / header['project_id'] / 'publications' / \
                        f"{header['generation']}.{tier}.json"
                    body = stored.read_bytes().split(b'\n', 1)[1]
                    body = body.replace(header['project_id'].encode(), b'PROJECT')
                    (out / f'{repo.name}.{tier}.json').write_bytes(body)
                print(f'dumped {repo.name}: {", ".join(sorted(tiers))}')
        finally:
            client.close()
    return 0


def compare(base: Path, new: Path) -> int:
    differ = 0
    for left in sorted(base.glob('*.json')):
        right = new / left.name
        if not right.exists():
            print(f'MISSING {left.name}')
            differ += 1
            continue
        a, b = left.read_bytes(), right.read_bytes()
        if a == b:
            print(f'SAME    {left.name}')
            continue
        differ += 1
        da, db = json.loads(a), json.loads(b)
        parts = []
        for key in sorted(set(da) | set(db)):
            va, vb = da.get(key), db.get(key)
            if va == vb:
                continue
            if isinstance(va, list) and isinstance(vb, list):
                sa = {json.dumps(x, sort_keys=True) for x in va}
                sb = {json.dumps(x, sort_keys=True) for x in vb}
                parts.append(f'{key} -{len(sa - sb)} +{len(sb - sa)}')
            else:
                parts.append(key)
        print(f'DIFFER  {left.name}: {"; ".join(parts)}')
    return 1 if differ else 0


def main() -> int:
    if len(sys.argv) >= 4 and sys.argv[1] == 'dump':
        return dump(Path(sys.argv[2]), [Path(r).resolve() for r in sys.argv[3:]])
    if len(sys.argv) == 4 and sys.argv[1] == 'compare':
        return compare(Path(sys.argv[2]), Path(sys.argv[3]))
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == '__main__':
    sys.exit(main())
