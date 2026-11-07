#!/usr/bin/env python3
"""UI3: what failed is red (`AtlasTheme.failure`), never amber, which means
waiting on the user. Fails when a view line paints a failure amber: a
`.failure` or `.failed` case, an `AtlasIssue`, or a "Couldn't" message.
Run by `verify.sh fast`."""
import pathlib
import re
import sys

FAILURE = re.compile(r"(case \.failure|\.failed\b|AtlasIssue\(|Couldn’t|Couldn't)")
found = []
for path in sorted(pathlib.Path(__file__).resolve().parent.parent.joinpath("Atlas/Views").glob("*.swift")):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if "AtlasTheme.amber" not in line or not FAILURE.search(line):
            continue
        # A ternary may name the failure and give it the failure colour.
        if "AtlasTheme.failure" in line or "AtlasTheme.danger" in line:
            continue
        found.append(f"{path.name}:{number}: {line.strip()[:160]}")
if found:
    print("A failure drawn in amber (UI3: use AtlasTheme.failure):\n" + "\n".join(found))
    sys.exit(1)
