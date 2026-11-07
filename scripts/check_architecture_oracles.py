#!/usr/bin/env python3
"""Checks the architecture oracle fixtures (Runtime/fixtures/architecture/README.md).

Shape, unique and resolving keys, protocol vocabularies, and with --corpus every
citation against the pinned commit (read with `git show`, so the working tree
cannot mask a stale citation). Synthetic citations are checked against files.json.

Usage: python3 scripts/check_architecture_oracles.py [--corpus DIR]... [--skip-missing] [--case NAME]

--corpus may be given more than once: each case's checkout is looked up by name
in each directory, in order (SM26: the `atlas-current` case is the Atlas
repository itself, so its directory is the one holding this checkout). A case
whose checkout is in none of them is an error, unless --skip-missing is given:
it is then checked for shape only, and listed.
"""
import base64
import json
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "Runtime/fixtures/architecture"

ENTITY_KINDS = {"repository", "source_group", "application", "library", "component", "interface", "setting", "datastore",
                "channel", "external_endpoint", "ingress", "build_step"}
FAMILIES = {"contains", "builds", "packages", "imports", "references", "registers", "serves", "routes", "configured_endpoint",
            "calls", "reads", "writes", "publishes", "receives", "starts_after", "launches", "binds"}
CONTEXT_KINDS = {"compose", "kubernetes", "kustomize", "skaffold", "cargo", "swiftpm", "xcode", "npm", "python", "go",
                 "dockerfile", "traefik", "cloudflare", "supabase"}
CONDITION_KINDS = {"environment_equals", "profile_active", "feature_enabled", "target_matches", "build_scope", "expression"}
TICKET = re.compile(r"^(SM(0[6-9]|1[0-9]|2[0-7])|AM[0-9]|N[0-9]{1,2})(\.[0-9])?$")
CODE = re.compile(r"^[a-z][a-z0-9_]{0,63}$")

errors = []


def error(case, message):
    errors.append(f"{case}: {message}")


def unpad(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


class Source:
    """Reads cited files from a pinned commit or a synthetic files.json."""

    def __init__(self, case, oracle, directory, corpus):
        self.case, self.files, self.repo, self.commit = case, None, None, None
        if oracle.get("synthetic"):
            spec = json.loads((directory / oracle["synthetic"]).read_text())
            if spec.get("schema") != "atlas.architecture-synthetic-repo" or spec.get("schema_version") != 1:
                error(case, "files.json has the wrong schema")
            self.files = {}
            for entry in spec.get("entries", []):
                raw = unpad(entry["path"])
                if base64.urlsafe_b64encode(raw).decode().rstrip("=") != entry["path"]:
                    error(case, f"files.json path {entry['path']} is not canonical base64url")
                if entry["type"] == "file":
                    data = entry["content"].encode() if "content" in entry else base64.b64decode(entry["content_base64"])
                    self.files[raw] = data
                elif entry["type"] not in ("symlink", "gitlink"):
                    error(case, f"files.json entry type {entry['type']}")
        elif corpus:
            name = oracle["corpus"]["name"]
            self.repo = next((d / name for d in corpus if (d / name / ".git").exists()), None)
            self.commit = oracle["corpus"]["commit"]
            if self.repo is None:
                if SKIP_MISSING:
                    unchecked.append(case)
                else:
                    error(case, f"corpus checkout {name} is missing from {', '.join(map(str, corpus))}")

    def read(self, raw_path):
        if self.files is not None:
            return self.files.get(raw_path)
        if self.repo is None:
            return None
        result = subprocess.run(["git", "-C", str(self.repo), "show", f"{self.commit}:{raw_path.decode('utf-8', 'surrogateescape')}"],
                                capture_output=True)
        return result.stdout if result.returncode == 0 else b"\0missing"

    @property
    def available(self):
        return self.files is not None or self.repo is not None


def check_cites(case, source, cites, where):
    if not isinstance(cites, list) or not cites:
        error(case, f"{where}: cite must be a non-empty list")
        return
    for cite in cites:
        if set(cite) - {"path", "path_base64", "lines", "text"} or ("path" in cite) == ("path_base64" in cite):
            error(case, f"{where}: cite needs exactly one of path/path_base64 plus lines and text")
            continue
        lines = cite.get("lines")
        if not (isinstance(lines, list) and len(lines) == 2 and all(isinstance(n, int) and n >= 1 for n in lines) and lines[0] <= lines[1]):
            error(case, f"{where}: lines {lines} must be [first, last] with 1 <= first <= last")
            continue
        if not source.available:
            continue
        raw = cite["path"].encode() if "path" in cite else unpad(cite["path_base64"])
        data = source.read(raw)
        if data is None or data == b"\0missing":
            error(case, f"{where}: cited file {raw!r} does not exist at the pinned revision")
            continue
        text_lines = data.split(b"\n")
        if data.endswith(b"\n"):
            text_lines.pop()
        if lines[1] > len(text_lines):
            error(case, f"{where}: {raw.decode(errors='replace')} has {len(text_lines)} lines, cited {lines}")
            continue
        actual = text_lines[lines[0] - 1].rstrip(b"\r").decode("utf-8", "replace")
        if actual != cite["text"]:
            error(case, f"{where}: {raw.decode(errors='replace')}:{lines[0]} is {actual!r}, cited {cite['text']!r}")


def check_conditions(case, conditions, where):
    if not isinstance(conditions, list):
        error(case, f"{where}: conditions must be a list")
        return
    for c in conditions:
        if set(c) - {"kind", "subject", "value", "negated"} or c.get("kind") not in CONDITION_KINDS or not isinstance(c.get("negated"), bool):
            error(case, f"{where}: invalid condition {c}")
        elif (c["kind"] == "environment_equals") != ("value" in c):
            error(case, f"{where}: value is required exactly for environment_equals")


def check_case(directory, corpus):
    case = str(directory.relative_to(FIXTURES))
    oracle = json.loads((directory / "expected.json").read_text())
    allowed = {"schema", "schema_version", "case", "description", "corpus", "synthetic", "scope", "contexts", "entities",
               "relations", "coverage", "complete", "forbidden"}
    if set(oracle) - allowed:
        error(case, f"unknown fields {sorted(set(oracle) - allowed)}")
    if oracle.get("schema") != "atlas.architecture-oracle" or oracle.get("schema_version") != 1:
        error(case, "wrong schema")
    if oracle.get("case") != directory.name:
        error(case, f"case {oracle.get('case')} does not match the directory")
    if not (directory / "README.md").exists():
        error(case, "README.md is missing")
    if oracle.get("scope") not in ("declarations", "full"):
        error(case, "scope must be declarations or full")
    synthetic = case.startswith("synthetic/")
    if synthetic != bool(oracle.get("synthetic")) or synthetic != (oracle.get("corpus") is None):
        error(case, "synthetic cases name files.json and have corpus null; corpus cases the reverse")
    if not synthetic:
        c = oracle.get("corpus") or {}
        if set(c) != {"name", "commit", "license"} or not re.fullmatch(r"[0-9a-f]{40}", c.get("commit", "")):
            error(case, "corpus needs name, 40-hex commit and license")
    source = Source(case, oracle, directory, corpus)

    contexts = {}
    for ctx in oracle.get("contexts", []):
        where = f"context {ctx.get('key')}"
        if set(ctx) - {"key", "kind", "name", "inputs", "profiles", "is_default", "parent", "elsewhere", "cite"} or ctx.get("kind") not in CONTEXT_KINDS:
            error(case, f"{where}: invalid fields or kind")
        if ctx.get("key") in contexts:
            error(case, f"{where}: duplicate key")
        contexts[ctx.get("key")] = ctx
        check_cites(case, source, ctx.get("cite"), where)
    for ctx in contexts.values():
        if ctx.get("parent") is not None and ctx["parent"] not in contexts:
            error(case, f"context {ctx['key']}: unknown parent {ctx['parent']}")

    entities = {}
    for e in oracle.get("entities", []):
        where = f"entity {e.get('key')}"
        if set(e) - {"key", "kind", "name", "context", "parent", "occurs_in", "technology", "unresolved", "ticket", "cite", "note"}:
            error(case, f"{where}: unknown fields {sorted(set(e) - {'key'})}")
        if e.get("kind") not in ENTITY_KINDS:
            error(case, f"{where}: kind {e.get('kind')}")
        if not isinstance(e.get("name"), str) or not e["name"]:
            error(case, f"{where}: name")
        if not TICKET.match(e.get("ticket", "")):
            error(case, f"{where}: ticket {e.get('ticket')}")
        if e.get("unresolved") is not None and not CODE.match(e["unresolved"]):
            error(case, f"{where}: unresolved code")
        if e.get("key") in entities:
            error(case, f"{where}: duplicate key")
        entities[e.get("key")] = e
        if e.get("kind") != "repository":
            check_cites(case, source, e.get("cite"), where)
    for e in entities.values():
        if e.get("context") is not None and e["context"] not in contexts:
            error(case, f"entity {e['key']}: unknown context {e['context']}")
        if e.get("parent") is not None and e["parent"] not in entities:
            error(case, f"entity {e['key']}: unknown parent {e['parent']}")
        for ctx in e.get("occurs_in", []):
            if ctx not in contexts:
                error(case, f"entity {e['key']}: occurs_in unknown context {ctx}")
            elif e.get("context") is not None and ctx != e["context"]:
                error(case, f"entity {e['key']}: a homed entity occurs only in its home context")
    matches = {}
    for e in entities.values():
        identity = (e.get("kind"), e.get("name"), e.get("context"), e.get("parent"))
        if identity in matches:
            error(case, f"entities {matches[identity]} and {e['key']} cannot be told apart")
        matches[identity] = e["key"]

    for i, r in enumerate(oracle.get("relations", [])):
        where = f"relation {i} {r.get('family')} {r.get('source')}->{r.get('target')}"
        if set(r) - {"family", "source", "target", "context", "label", "protocol", "conditions", "ticket", "cite", "note"}:
            error(case, f"{where}: unknown fields")
        if r.get("family") not in FAMILIES:
            error(case, f"{where}: family")
        for end in ("source", "target"):
            if r.get(end) not in entities:
                error(case, f"{where}: unknown {end}")
        if r.get("context") is not None and r["context"] not in contexts:
            error(case, f"{where}: unknown context")
        if r.get("family") in ("routes", "configured_endpoint", "starts_after") and r.get("context") is None:
            error(case, f"{where}: this family needs a context")
        if not TICKET.match(r.get("ticket", "")):
            error(case, f"{where}: ticket")
        check_conditions(case, r.get("conditions"), where)
        check_cites(case, source, r.get("cite"), where)

    for i, n in enumerate(oracle.get("coverage", [])):
        where = f"coverage {i} {n.get('code')}"
        if set(n) - {"subject", "code", "ticket", "cite", "note"} or n.get("subject") not in entities or not CODE.match(n.get("code", "")):
            error(case, f"{where}: invalid")
        if not TICKET.match(n.get("ticket", "")):
            error(case, f"{where}: ticket")
        check_cites(case, source, n.get("cite"), where)

    complete = oracle.get("complete", {})
    if not isinstance(complete.get("contexts", False), bool):
        error(case, "complete.contexts must be a boolean")
    if set(complete) - {"kinds", "families", "contexts"} or set(complete.get("kinds", [])) - ENTITY_KINDS or set(complete.get("families", [])) - FAMILIES:
        error(case, "complete lists unknown kinds or families")

    forbidden = oracle.get("forbidden", {})
    if set(forbidden) - {"entities", "relations", "text"}:
        error(case, "forbidden has unknown fields")
    for i, f in enumerate(forbidden.get("entities", [])):
        if set(f) - {"kind", "name", "context", "reason", "cite"} or not f.get("reason") or (f.get("kind") and f["kind"] not in ENTITY_KINDS):
            error(case, f"forbidden entity {i}: invalid")
        check_cites(case, source, f.get("cite"), f"forbidden entity {i}")
    for i, f in enumerate(forbidden.get("relations", [])):
        where = f"forbidden relation {i}"
        families = f.get("families")
        if set(f) - {"families", "source", "target", "context", "reason", "cite"} or not f.get("reason") or not isinstance(families, list) \
                or not (families == ["*"] or set(families) <= FAMILIES):
            error(case, f"{where}: invalid")
        for end in ("source", "target"):
            value = f.get(end)
            pattern = isinstance(value, dict) and set(value) <= {"kind", "name"} and bool(value.get("name"))
            if not (pattern or value == "*" or (isinstance(value, str) and value in entities)):
                error(case, f"{where}: {end} must be \"*\", an entity key or a {{kind?, name}} pattern")
        check_cites(case, source, f.get("cite"), where)
    for i, f in enumerate(forbidden.get("text", [])):
        if set(f) - {"value", "reason", "cite"} or not f.get("value") or not f.get("reason"):
            error(case, f"forbidden text {i}: invalid")
        check_cites(case, source, f.get("cite"), f"forbidden text {i}")
        # The forbidden value must occur in its cited line, or the rule proves nothing.
        cite = (f.get("cite") or [{}])[0]
        if source.available and "text" in cite and f.get("value") and f["value"] not in cite["text"]:
            error(case, f"forbidden text {i}: value does not occur in its first citation")
    return case


unchecked = []
SKIP_MISSING = "--skip-missing" in sys.argv


def main():
    corpus = [pathlib.Path(sys.argv[i + 1]) for i, a in enumerate(sys.argv) if a == "--corpus"]
    cases = sorted(p.parent for p in FIXTURES.rglob("expected.json"))
    if "--case" in sys.argv:
        wanted = sys.argv[sys.argv.index("--case") + 1]
        cases = [c for c in cases if str(c.relative_to(FIXTURES)) == wanted]
        if not cases:
            print(f"no case {wanted}")
            return 1
    checked = [check_case(directory, corpus) for directory in cases]
    if errors:
        print("\n".join(errors))
        print(f"{len(errors)} problems in {len(checked)} oracle cases")
        return 1
    if not corpus:
        print(f"{len(checked)} oracle cases OK (shape only; pass --corpus to check citations)")
    elif unchecked:
        print(f"{len(checked)} oracle cases OK (citations checked against the corpus, except {len(unchecked)} skipped without a checkout: {', '.join(unchecked)})")
    else:
        print(f"{len(checked)} oracle cases OK (citations checked against the corpus)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
