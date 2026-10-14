# python-imports (synthetic)

The SM22 Python imports lens on a src-layout CLI shaped like a small data
pipeline: `pyproject.toml` declares the Hatch package `src/solo_cli`, which has
an `adapters` subpackage, and `tests/` imports the package.

Expected:
- `imports` from `src/solo_cli` to `adapters` (cli.py), from `adapters` to
  `src/solo_cli` (absolute, `..` relative and package-level from-imports of
  `models`), and from `tests` to `src/solo_cli`. Imports inside one folder
  (cli → pipeline → models, settings) join one owner and are not relations.
- Not relations: `typer`, `pytest`, `os`, the `json` import inside a function
  and the settings import inside `try`. The latter two are counted in the
  `python_nested_imports_unsupported` note.
- `complete` covers `imports`: no other import relation may appear.
