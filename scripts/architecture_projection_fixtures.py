#!/usr/bin/env python3
"""Publication fixtures for the projection tests (SM07).

Builds a valid `architecture_map_v1` publication from an oracle's expected facts
(`Runtime/fixtures/architecture/<case>/expected.json`), with the SM03 reference
helpers for canonical bytes and derived IDs. The adapters that will produce these
facts arrive later (SM10, SM11), so this stands in for their output: every
expected entity, context, occurrence and relation, with evidence taken from the
oracle's citations. An oracle `parent` becomes a `contains` relation.

Usage: python3 scripts/architecture_projection_fixtures.py [--check]
"""
import base64
import copy
import hashlib
import json
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from architecture_vectors import canon, canonicalize, path, sha  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parents[1]
ORACLES = ROOT / "Runtime/fixtures/architecture"
OUT = ROOT / "Core/Tests/AtlasCoreTests/Fixtures/Architecture"
CASES = ["fastapi-default"]


def local(key: str) -> str:
    return base64.urlsafe_b64encode(key.encode()).decode().rstrip("=")


def build(case: str) -> dict:
    oracle = json.loads((ORACLES / case / "expected.json").read_text())
    evidence = {}

    def cite(cites):
        steps = []
        for c in cites or []:
            raw = c["path"].encode()
            record = {"path": path(raw), "digest": sha(b"oracle:" + raw), "start": 0, "end": 0,
                      "line_start": c["lines"][0], "line_end": c["lines"][1]}
            # Distinct citations of one file need distinct ranges to stay distinct records.
            record["start"] = record["end"] = 0
            key = (record["path"], c["lines"][0], c["lines"][1])
            if key not in evidence:
                record["start"], record["end"] = len(evidence) * 2, len(evidence) * 2 + 1
                evidence[key] = record
            steps.append({"evidence_id": key})
        return steps

    contexts = {c["key"]: {"id": "oracle:ctx." + local(c["key"]), "kind": c["kind"], "name": c["name"], "adapter": "oracle",
                           "inputs": [path(i.encode()) for i in c["inputs"]], "is_default": c["is_default"],
                           "profiles": list(c["profiles"])} for c in oracle["contexts"]}
    ids = {e["key"]: "oracle:" + local(e["key"]) for e in oracle["entities"]}
    entities, relations, occurrences = [], [], []
    for e in oracle["entities"]:
        record = {"id": ids[e["key"]], "kind": e["kind"], "name": e["name"], "adapter": "oracle",
                  "owned_paths": [""] if e["kind"] == "repository" else [], "proof": cite(e.get("cite")), "evidence_count": 0}
        if e.get("context"):
            record["context_id"] = contexts[e["context"]]["id"]
        if e.get("unresolved"):
            record["unresolved"] = e["unresolved"]
        if e.get("technology"):
            record["technology"] = {"id": e["technology"], "label": e["technology"].capitalize(),
                                    "basis": {"kind": "image_repository", "key": e["technology"]}}
        entities.append(record)
        for ctx in e.get("occurs_in", []):
            occurrences.append({"entity_id": record["id"], "context_id": contexts[ctx]["id"]})
        if e.get("parent"):
            relations.append({"family": "contains", "source": ids[e["parent"]], "target": record["id"], "adapter": "oracle",
                              "proof": [], "evidence_count": 0, "conditions": []})
    for r in oracle["relations"]:
        record = {"family": r["family"], "source": ids[r["source"]], "target": ids[r["target"]], "adapter": "oracle",
                  "proof": cite(r.get("cite")), "evidence_count": 0,
                  "conditions": [{k: v for k, v in c.items() if k in ("kind", "subject", "value", "negated")} for c in r["conditions"]]}
        if r.get("context"):
            record["context_id"] = contexts[r["context"]]["id"]
        for field in ("label", "protocol"):
            if r.get(field):
                record[field] = r[field]
        relations.append(record)
    for record in evidence.values():
        record["id"] = None
    evidence_list = list(evidence.values())
    pub = {
        "schema": "atlas.architecture-publication", "schema_version": 1,
        "project_id": "00000000-0000-4000-8000-000000000007", "generation": 1, "tier": "full",
        "profile": {"id": "default", "version": 1},
        "input_fingerprint": sha(case.encode()), "semantic_revision": "", "publication_id": "",
        "adapters": [{"id": "atlas", "version": 1}, {"id": "oracle", "version": 1}],
        "entities": entities, "relations": relations, "evidence": evidence_list,
        "contexts": list(contexts.values()), "coverage": [], "occurrences": occurrences,
    }
    # Resolve evidence keys to derived IDs, then let the reference canonicalize.
    from architecture_vectors import evidence_id
    by_key = {}
    for key, record in evidence.items():
        record["id"] = evidence_id(record)
        by_key[key] = record["id"]
    for record in entities + relations:
        record["proof"] = [{"evidence_id": by_key[step["evidence_id"]]} for step in record["proof"]]
        record["evidence_count"] = len(record["proof"])
    return canonicalize(pub)


def main():
    check = "--check" in sys.argv
    OUT.mkdir(parents=True, exist_ok=True)
    stale = []
    for case in CASES:
        data = canon(build(case))
        target = OUT / f"{case}.full.json"
        if check:
            if not target.exists() or target.read_bytes() != data:
                stale.append(target.name)
        else:
            target.write_bytes(data)
    if stale:
        sys.exit(f"stale projection fixtures: {', '.join(stale)}")
    print(f"{len(CASES)} projection fixture(s) {'checked' if check else 'written'}")


if __name__ == "__main__":
    main()
