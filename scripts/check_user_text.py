#!/usr/bin/env python3
"""PL16: words a user shouldn't have to know stay out of what Noon shows them.

Scans the Swift string literals in Atlas/ and Core's user text (UserText*.swift and
the other files that build sentences for the window) for: provider, observation,
evidence, retained, membership, session identity, runtime. What's inside an
interpolation (`\\(session.provider)`) is code, not words, and is skipped; so are
comments, `Logger`/`diag` lines, key and identifier strings (no space and no
capital, like "agent_options_v1"), and lines marked `// user-text: internal`
(a string no user reads: a preference key, a log line). Exit 1 lists each hit."""
import pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
WORDS = re.compile(r"\b(providers?|observations?|evidence|retained|membership|session identity|runtime)\b", re.I)
# PL24: the old name, as a reader sees it (lowercase file and branch names that tools
# read, `.git/atlas-iso`, `atlas/<id>`, stay).
NAME = re.compile(r"\bAtlas\b")
FILES = sorted(list((ROOT / 'Atlas').rglob('*.swift')) + list((ROOT / 'Core/Sources/AtlasCore').rglob('*.swift')))
LITERAL = re.compile(r'"((?:[^"\\\n]|\\.)*)"')


def words_of(literal: str) -> str:
    # Drop interpolations, balancing parentheses.
    out, i = [], 0
    while i < len(literal):
        if literal.startswith('\\(', i):
            depth, i = 1, i + 2
            while i < len(literal) and depth:
                depth += {'(': 1, ')': -1}.get(literal[i], 0)
                i += 1
            out.append(' ')
            continue
        out.append(literal[i]); i += 1
    return ''.join(out)


def scan(lines, name):
    found_hits = []
    for number, line in enumerate(lines, 1):
        stripped = line.strip()
        if stripped.startswith('//') or 'user-text: internal' in line or re.search(r'\b(Logger|diag|log\.|os_log|print\()', line):
            continue
        code = line.split('//')[0] if '"' not in line.split('//')[-1] else line
        for match in LITERAL.finditer(code):
            if re.search(r'(contains|hasPrefix|hasSuffix|range\(of)\(?\s*$', code[:match.start()]):
                continue
            text = words_of(match.group(1))
            if ' ' not in text.strip() and not any(c.isupper() for c in text):
                continue
            found = WORDS.search(text) or NAME.search(text)
            if found:
                found_hits.append(f"{name}:{number}: '{found.group(0)}' in \"{match.group(1)[:90]}\"")
    return found_hits


if '--self-test' in sys.argv:
    sample = ['Text("Retained history only.")', 'Text("\\(session.provider) is ready")', 'if detail.contains("Runtime disconnected") {',
              '// "evidence" in a comment', 'let key = "agent_options_v1"', 'Text("Loading evidence…") // user-text: internal']
    got = scan(sample, 'sample')
    assert len(got) == 1 and 'Retained' in got[0], got
    print('check_user_text self-test: one hit of six, as expected'); sys.exit(0)

hits = []
for path in FILES:
    for number, line in enumerate(path.read_text().splitlines(), 1):
        stripped = line.strip()
        if stripped.startswith('//') or 'user-text: internal' in line or re.search(r'\b(Logger|diag|log\.|os_log|print\()', line):
            continue
        code = line.split('//')[0] if '"' not in line.split('//')[-1] else line
        for match in LITERAL.finditer(code):
            # A pattern matched against a reply (`detail.contains("…")`) isn't shown.
            if re.search(r'(contains|hasPrefix|hasSuffix|range\(of)\(?\s*$', code[:match.start()]):
                continue
            text = words_of(match.group(1))
            if ' ' not in text.strip() and not any(c.isupper() for c in text):
                continue  # a key or an identifier
            found = WORDS.search(text) or NAME.search(text)
            if found:
                hits.append(f"{path.relative_to(ROOT)}:{number}: '{found.group(0)}' in \"{match.group(1)[:90]}\"")
if hits:
    print("Words a user shouldn't need (PL16); say it plainly, or mark a string no user reads `// user-text: internal`:")
    print('\n'.join(hits))
    sys.exit(1)
print('check_user_text: no internal words in user-visible strings')
