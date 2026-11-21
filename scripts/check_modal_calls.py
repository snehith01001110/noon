#!/usr/bin/env python3
"""OG5: no dialog nested inside an operation.

Every `runModal()` in the app (`Atlas/`) and AtlasCore carries a `modal:` note on its
line saying why it is safe there: called straight from an event (a button, a menu
item, AppKit's own callback), or no window to attach a sheet to. A question asked in
async code (a `Task`, `AtlasStore.perform`, a SwiftUI `.task`) uses
`AlertSheet.ask` or `AlertSheet.choose` instead: `runModal()` there nests a run loop
inside a main-queue job, which holds every other main-queue block and main-actor job
(the runtime's replies, the window's updates) until the dialog closes
(`scripts/test_modal_hold.sh` proves it).

    check_modal_calls.py [--self-test]"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
CALL = re.compile(r'\.runModal\(\)')


def findings(path, text):
    out = []
    for number, line in enumerate(text.splitlines(), 1):
        code = line.split('//', 1)[0] if not line.lstrip().startswith('///') else ''
        if CALL.search(code) and 'modal:' not in line:
            out.append(f'{path}:{number}: runModal() without a `modal:` note; inside async code use '
                       'AlertSheet.ask/choose (a sheet), else say why it is safe')
    return out


def self_test():
    cases = {
        'guard alert.runModal() == .OK else { return }': 1,
        'guard alert.runModal() == .OK else { return } // modal: from the Stop button': 0,
        'let r = panel.runModal() /* modal: from a menu item */': 0,
        '/// `runModal()` there nests a run loop': 0,
        '_ = await AlertSheet.ask(alert)': 0,
    }
    for line, expected in cases.items():
        got = len(findings('x.swift', line))
        assert got == expected, (line, got)
    print('check_modal_calls: self-test passed')


def main():
    if sys.argv[1:] == ['--self-test']:
        self_test()
        return 0
    problems = []
    for folder in ('Atlas', 'Core/Sources'):
        for path in sorted((ROOT / folder).rglob('*.swift')):
            problems += findings(path.relative_to(ROOT), path.read_text())
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print('check_modal_calls: every runModal() says why it is safe')
    return 0


if __name__ == '__main__':
    sys.exit(main())
