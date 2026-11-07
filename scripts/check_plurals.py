#!/usr/bin/env python3
"""UI5/FB1: a count interpolated before a plural noun ("\\(n) files") reads "1 files"
for one. Use `Plural.count(n, "file")`, or mark a line whose count is never 1 (a
limit, a page size) with `plural-ok`. Exit 1 listing the lines that do neither."""
import pathlib, re, subprocess, sys

NOUNS = "files|workspaces|items|tasks|changes|commits|connections|systems|agents|folders|projects"
PATTERN = re.compile(r"\\\((?:[^()]|\([^()]*\))*\) (" + NOUNS + r")\b")  # one level of nested calls, as in \(n.formatted())
root = pathlib.Path(__file__).resolve().parent.parent
paths = subprocess.run(["git", "ls-files", "Atlas/*.swift", "Core/Sources/*.swift"], cwd=root,
                       capture_output=True, text=True, check=True).stdout.split()
found = []
for path in paths:
    for number, line in enumerate((root / path).read_text().splitlines(), 1):
        if PATTERN.search(line) and "Plural.count" not in line and "== 1" not in line and "plural-ok" not in line:
            found.append(f"{path}:{number}: {line.strip()}")
if found:
    print("Counts before a plural noun read wrong for one; use Plural.count or mark the line plural-ok:")
    print("\n".join(found))
    sys.exit(1)
print("plural counts OK")
