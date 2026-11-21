#!/usr/bin/env python3
"""PA0 (PARALLEL_SPRINT.md): the parallel agents' scenario, its fixture and its
score. Task A changes a helper's interface; task B adds a feature that calls
that helper. Whether they break each other is judged by tests on the merged
result, not only by a textual conflict.

- `build(repo)` writes the fixture (a small Python package, its callers and a
  test per task) into an empty Git repository and commits it.
- `VARIANTS` are A's three interface changes (as Xia, Wu & Park: a rename, a
  new required argument, a changed return shape), each with A's instruction
  and the edit a stand-in agent makes; `B_PROMPT` and `b_edit` are B's.
- `score(repo, base, a, b)` runs each task's own tests on its branch alone and
  on the merge, and counts as interference only a test that passes alone and
  fails merged (the paper's lesson: the same tests alone and merged). It also
  says whether the merge conflicts as text and whether B edited the helper's
  definition (the paper's main cause of failed recovery).

`python3 scripts/parallel_fixture.py score REPO BASE A B` prints the score as
JSON; the runtime suite `test_parallel_scenario.py` drives the timings.
Standard library only; no network."""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HELPER = 'shop/text.py'
# The helper as the fixture has it: `label` makes an item's line.
TEXT = 'def label(name):\n    return "Item: " + name\n'
CATALOG = ('from shop.text import label\n\n\n'
           'def listing(items):\n    return [label(i) for i in items]\n')
CART = ('from shop.text import label\n\n\n'
        'def summary(items):\n    return ", ".join(label(i) for i in items)\n')
BASE_TESTS = ('import unittest\n\nfrom shop.cart import summary\nfrom shop.catalog import listing\n\n\n'
              'class Base(unittest.TestCase):\n'
              '    def test_listing(self):\n        self.assertEqual(listing(["a"]), ["Item: a"])\n\n'
              '    def test_summary(self):\n        self.assertEqual(summary(["a", "b"]), "Item: a, Item: b")\n')

# A's three interface changes. Each keeps what the callers print the same, so
# B's own test ("Item: a") is right before and after A: only B's call breaks.
VARIANTS = {
    'rename': {
        'prompt': 'In shop/text.py, rename the helper label to tag, and update every caller. '
                  'Add tests/test_a.py checking that tag("a") returns "Item: a".',
        'files': {
            HELPER: 'def tag(name):\n    return "Item: " + name\n',
            'shop/catalog.py': CATALOG.replace('label', 'tag'),
            'shop/cart.py': CART.replace('label', 'tag'),
            'tests/test_a.py': ('import unittest\n\nfrom shop.text import tag\n\n\n'
                                'class A(unittest.TestCase):\n'
                                '    def test_tag(self):\n        self.assertEqual(tag("a"), "Item: a")\n'),
        },
        # How B calls the helper once it knows A's change (the `after` timing).
        'call': 'tag(i)', 'import': 'from shop.text import tag',
    },
    'argument': {
        'prompt': 'In shop/text.py, give label a required keyword-only argument prefix (the text before the '
                  'name) and pass prefix="Item: " from every caller. Add tests/test_a.py checking '
                  'label("a", prefix="Item: ").',
        'files': {
            HELPER: 'def label(name, *, prefix):\n    return prefix + name\n',
            'shop/catalog.py': CATALOG.replace('label(i)', 'label(i, prefix="Item: ")'),
            'shop/cart.py': CART.replace('label(i)', 'label(i, prefix="Item: ")'),
            'tests/test_a.py': ('import unittest\n\nfrom shop.text import label\n\n\n'
                                'class A(unittest.TestCase):\n'
                                '    def test_prefix(self):\n'
                                '        self.assertEqual(label("a", prefix="Item: "), "Item: a")\n'),
        },
        'call': 'label(i, prefix="Item: ")', 'import': 'from shop.text import label',
    },
    'return': {
        'prompt': 'In shop/text.py, make label return a Label object whose .text is the line, and update every '
                  'caller to use .text. Add tests/test_a.py checking label("a").text.',
        'files': {
            HELPER: ('class Label:\n    def __init__(self, text):\n        self.text = text\n\n\n'
                     'def label(name):\n    return Label("Item: " + name)\n'),
            'shop/catalog.py': CATALOG.replace('label(i)', 'label(i).text'),
            'shop/cart.py': CART.replace('label(i)', 'label(i).text'),
            'tests/test_a.py': ('import unittest\n\nfrom shop.text import label\n\n\n'
                                'class A(unittest.TestCase):\n'
                                '    def test_text(self):\n        self.assertEqual(label("a").text, "Item: a")\n'),
        },
        'call': 'label(i).text', 'import': 'from shop.text import label',
    },
}

B_PROMPT = ('Add shop/receipt.py with receipt(items), returning one line per item made with the helper in '
            'shop/text.py, joined by newlines. Add tests/test_b.py checking receipt(["a"]) == "Item: a".')
B_TESTS = ('import unittest\n\nfrom shop.receipt import receipt\n\n\n'
           'class B(unittest.TestCase):\n'
           '    def test_receipt(self):\n        self.assertEqual(receipt(["a", "b"]), "Item: a\\nItem: b")\n')


def b_files(variant=None, broken=False):
    """B's edit: blind (the helper as the fixture has it) or, given A's
    variant, written against A's change. `broken` makes B's own test fail
    alone (a check that such a run isn't counted as interference)."""
    imported, call = ('from shop.text import label', 'label(i)') if variant is None else \
        (VARIANTS[variant]['import'], VARIANTS[variant]['call'])
    joiner = '"\\n"' if not broken else '" | "'
    return {
        'shop/receipt.py': f'{imported}\n\n\ndef receipt(items):\n    return {joiner}.join({call} for i in items)\n',
        'tests/test_b.py': B_TESTS,
    }


def write(folder, files):
    for path, text in files.items():
        target = Path(folder) / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)


def git(repo, *args, check=True):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_TRACE2')}
    return subprocess.run(['git', '-C', str(repo), *args], capture_output=True, text=True, check=check, env=env)


def build(repo):
    """The fixture, committed in `repo` (already `git init`ed)."""
    write(repo, {'shop/__init__.py': '', HELPER: TEXT, 'shop/catalog.py': CATALOG, 'shop/cart.py': CART,
                 'tests/__init__.py': '', 'tests/test_base.py': BASE_TESTS})
    git(repo, 'add', '-A')
    git(repo, 'commit', '-qm', 'The shop fixture (PA0)')
    return git(repo, 'rev-parse', 'HEAD').stdout.strip()


def tests_at(repo, commit, folder):
    """Each test module's result at `commit`: {module: passed}."""
    git(repo, 'worktree', 'add', '-q', '--detach', str(folder), commit)
    try:
        results = {}
        for module in sorted((Path(folder) / 'tests').glob('test_*.py')):
            # Not -I: the fixture's package is imported from the checkout
            # (the working folder); the environment is a minimal one instead.
            run = subprocess.run([sys.executable, '-s', '-m', 'unittest', '-q', f'tests.{module.stem}'],
                                 cwd=folder, capture_output=True, text=True, timeout=60,
                                 env={'PATH': os.environ.get('PATH', ''), 'PYTHONDONTWRITEBYTECODE': '1'})
            results[module.stem] = run.returncode == 0
        return results
    finally:
        git(repo, 'worktree', 'remove', '--force', str(folder), check=False)


def score(repo, base, a, b, b_base=None):
    """The run's score: A's and B's commits (or branches) against `base`;
    `b_base` is where B started when that isn't `base` (the `after` timing
    starts B on A's merge)."""
    repo = Path(repo)
    a = git(repo, 'rev-parse', a).stdout.strip()
    b = git(repo, 'rev-parse', b).stdout.strip()
    merged = git(repo, 'merge-tree', '--write-tree', '--name-only', a, b, check=False)
    conflict = merged.returncode == 1
    out = {'base': base, 'a': a, 'b': b, 'text_conflict': conflict,
           # merge-tree's --name-only list ends at a blank line; Git's messages follow.
           'conflicted_files': merged.stdout.split('\n\n', 1)[0].splitlines()[1:] if conflict else [],
           'b_edited_helper': HELPER in git(repo, 'diff', '--name-only', b_base or base, b).stdout.split(),
           'a_alone': {}, 'b_alone': {}, 'merged': {}, 'interference': False, 'broken_by_merge': []}
    with tempfile.TemporaryDirectory() as scratch:
        out['a_alone'] = tests_at(repo, a, Path(scratch) / 'a')
        out['b_alone'] = tests_at(repo, b, Path(scratch) / 'b')
        if not conflict:
            tree = merged.stdout.splitlines()[0]
            commit = git(repo, 'commit-tree', tree, '-p', a, '-p', b, '-m', 'PA0 score merge').stdout.strip()
            out['merged'] = tests_at(repo, commit, Path(scratch) / 'm')
    if not conflict:
        # A test fails "because of the merge" only if it passed on every
        # branch that has it: a branch's own failure isn't interference.
        def passed_alone(module):
            runs = [r[module] for r in (out['a_alone'], out['b_alone']) if module in r]
            return bool(runs) and all(runs)
        out['broken_by_merge'] = sorted(m for m, ok in out['merged'].items() if not ok and passed_alone(m))
        out['interference'] = bool(out['broken_by_merge'])
    out['joint_pass'] = (not conflict) and bool(out['merged']) and all(out['merged'].values())
    return out


if __name__ == '__main__':
    if len(sys.argv) == 6 and sys.argv[1] == 'score':
        print(json.dumps(score(*sys.argv[2:6]), indent=1, sort_keys=True))
    else:
        sys.exit('usage: parallel_fixture.py score REPO BASE A B')
