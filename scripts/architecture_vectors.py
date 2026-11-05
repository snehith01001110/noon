#!/usr/bin/env python3
"""Independent reference for the architecture_map_v1 contract (docs/PROTOCOL.md).

Writes Runtime/fixtures/architecture/vectors/: one canonical valid publication and
single-defect mutations, each tagged with the error code both the Rust and Swift
decoders must report. Derived IDs, hashes and canonical bytes are computed here,
from the spec, so the vectors check both implementations rather than mirror one.

Usage: python3 scripts/architecture_vectors.py [--check]
"""
import base64
import copy
import hashlib
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
OUT = ROOT / "Runtime/fixtures/architecture/vectors"
SCHEMA = ROOT / "docs/architecture-publication.schema.json"


# --- canonical bytes -------------------------------------------------------

def canon(value) -> bytes:
    if isinstance(value, bool):
        return b"true" if value else b"false"
    if isinstance(value, int):
        assert value >= 0
        return str(value).encode()
    if isinstance(value, str):
        out = bytearray(b'"')
        for byte in value.encode("utf-8"):
            if byte == 0x22:
                out += b'\\"'
            elif byte == 0x5C:
                out += b"\\\\"
            elif byte < 0x20:
                out += b"\\u00%02x" % byte
            else:
                out.append(byte)
        out += b'"'
        return bytes(out)
    if isinstance(value, list):
        return b"[" + b",".join(canon(v) for v in value) + b"]"
    if isinstance(value, dict):
        items = sorted(value.items(), key=lambda kv: kv[0].encode("utf-8"))
        return b"{" + b",".join(canon(k) + b":" + canon(v) for k, v in items) + b"}"
    raise TypeError(type(value))


def H(tag: str, *fields) -> str:
    h = hashlib.sha256()
    for field in (tag,) + fields:
        data = b"" if field is None else (field if isinstance(field, bytes) else str(field).encode("utf-8"))
        h.update(len(data).to_bytes(8, "big"))
        h.update(data)
    return h.hexdigest()


def sha(data: bytes) -> str:
    return "sha256:" + hashlib.sha256(data).hexdigest()


def path(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode().rstrip("=")


def raw_path(encoded: str) -> bytes:
    """Sort key; an invalid encoding (in a mutation) sorts by its text."""
    try:
        return base64.urlsafe_b64decode(encoded + "=" * (-len(encoded) % 4)) if encoded else b""
    except Exception:
        return encoded.encode()


# --- derived identities and hashes -----------------------------------------

CONDITION_FIELDS = ("kind", "subject", "value", "negated")


def known_condition(c):
    """EN2: a condition as ids and order see it, without fields a newer schema added."""
    return {k: v for k, v in c.items() if k in CONDITION_FIELDS}


def relation_id(r):
    return "relation:" + H("atlas.relation.v1", r["adapter"], r["family"], r["source"], r["target"],
                           r.get("context_id"), r.get("label"), r.get("protocol"),
                           canon([known_condition(c) for c in r["conditions"]]))


def evidence_id(e):
    return "evidence:" + H("atlas.evidence.v1", e["path"], e["digest"], e["start"], e["end"])


def coverage_id(c):
    return "coverage:" + H("atlas.coverage.v1", c["adapter"], c["entity_id"])


def occurrence_id(o):
    return "occurrence:" + H("atlas.occurrence.v1", o["entity_id"], o["context_id"])


def note_key(n):
    return tuple((n.get(k) or "").encode() if n.get(k) is not None else b"" for k in ("code", "message", "path", "subject_id")), \
        tuple(0 if n.get(k) is None else 1 for k in ("path", "subject_id"))


def canonicalize(pub):
    """Sorts every array, recomputes derived IDs and remaps references to them."""
    for e in pub["entities"]:
        e["owned_paths"].sort(key=raw_path)
    evidence_map = {}
    for e in pub["evidence"]:
        new = evidence_id(e)
        if "id" in e:
            evidence_map[e["id"]] = new
        e["id"] = new
    for record in pub["entities"] + pub["relations"]:
        for step in record["proof"]:
            step["evidence_id"] = evidence_map.get(step["evidence_id"], step["evidence_id"])
    for c in pub["coverage"]:
        for n in c["notes"]:
            n["evidence_ids"] = [evidence_map.get(x, x) for x in n["evidence_ids"]]
    relation_map = {}
    for r in pub["relations"]:
        r["conditions"].sort(key=lambda c: canon(known_condition(c)))
        new = relation_id(r)
        if "id" in r:
            relation_map[r["id"]] = new
        r["id"] = new
    for c in pub["coverage"]:
        for n in c["notes"]:
            if n.get("subject_id") in relation_map:
                n["subject_id"] = relation_map[n["subject_id"]]
    for c in pub["coverage"]:
        c["id"] = coverage_id(c)
        for n in c["notes"]:
            n["evidence_ids"].sort(key=lambda s: s.encode())
        c["notes"].sort(key=lambda n: tuple(b"" if n.get(k) is None else b"\x01" + n[k].encode()
                                            for k in ("code", "message", "path", "subject_id")))
    for o in pub["occurrences"]:
        o["id"] = occurrence_id(o)
    for c in pub["contexts"]:
        c["profiles"].sort(key=lambda s: s.encode())
    for key in ("entities", "relations", "evidence", "contexts", "coverage", "occurrences"):
        pub[key].sort(key=lambda rec: rec["id"].encode())
    pub["adapters"].sort(key=lambda a: a["id"].encode())
    rehash(pub)
    return pub


ENVELOPE = ("project_id", "generation", "input_fingerprint", "publication_id")
NOT_SEMANTIC = ("semantic_revision", "tier", "profile", "adapters", "evidence")


def semantic(pub):
    """The records under the semantic schema's name, without proof, evidence
    counts and note evidence; a version 2 document's unknown fields kept (EN2)."""
    strip = lambda rec, keys: {k: v for k, v in rec.items() if k not in keys}
    out = strip(pub, ENVELOPE + NOT_SEMANTIC)
    out.update({
        "schema": "atlas.architecture-semantic",
        "entities": [strip(e, ("proof", "evidence_count")) for e in pub["entities"]],
        "relations": [strip(r, ("proof", "evidence_count")) for r in pub["relations"]],
        "coverage": [dict(c, notes=[strip(n, ("evidence_ids",)) for n in c["notes"]]) for c in pub["coverage"]],
    })
    return out


def rehash(pub):
    pub["semantic_revision"] = sha(canon(semantic(pub)))
    body = {k: v for k, v in pub.items() if k not in ENVELOPE}
    pub["publication_id"] = sha(canon(body))


# --- the valid base publication (a small FastAPI-shaped slice) --------------

def base_publication():
    compose, override, main_py = path(b"compose.yml"), path(b"compose.override.yml"), path(b"backend/app/main.py")
    d1 = sha(b"compose bytes"), sha(b"override bytes"), sha(b"main.py bytes")
    ev = [
        {"path": compose, "digest": d1[0], "start": 1180, "end": 1250, "line_start": 49, "line_end": 49},   # backend:
        {"path": compose, "digest": d1[0], "start": 600, "end": 612, "line_start": 20, "line_end": 20},     # db:
        {"path": compose, "digest": d1[0], "start": 1700, "end": 1790, "line_start": 64, "line_end": 64},   # DATABASE_URL
        {"path": compose, "digest": d1[0], "start": 1300, "end": 1320, "line_start": 51, "line_end": 54},   # depends_on
        {"path": override, "digest": d1[1], "start": 900, "end": 930, "line_start": 36, "line_end": 36},    # ports 8000:8000
        {"path": main_py, "digest": d1[2], "start": 1000, "end": 1060, "line_start": 35, "line_end": 35},   # include_router
        {"path": main_py, "digest": d1[2], "start": 0, "end": 0, "line_start": 1, "line_end": 1},           # path-only
    ]
    for e in ev:
        e["id"] = evidence_id(e)
    E = [e["id"] for e in ev]
    ctx = {"id": "compose:ZGVmYXVsdA", "kind": "compose", "name": "default", "adapter": "compose",
           "inputs": [compose, override], "is_default": True, "profiles": []}
    ctx_deploy = {"id": "compose:Y29tcG9zZS5kZXBsb3kueW1s", "kind": "compose", "name": "compose.deploy.yml", "adapter": "compose",
                  "inputs": [path(b"compose.deploy.yml")], "is_default": False, "profiles": ["prod"]}
    entities = [
        {"id": "structure:cmVwb3NpdG9yeQ", "kind": "repository", "name": "full-stack-fastapi-template", "adapter": "structure",
         "owned_paths": [""], "proof": [], "evidence_count": 0},
        {"id": "structure:ZGlyOmJhY2tlbmQ", "kind": "source_group", "name": "backend", "adapter": "structure",
         "owned_paths": [path(b"backend")], "proof": [], "evidence_count": 0, "legacy_area_key": "dir:YmFja2VuZA"},
        {"id": "compose:c2VydmljZTpiYWNrZW5k", "kind": "application", "name": "backend", "adapter": "compose",
         "owned_paths": [path(b"backend/app"), path(b"backend/Dockerfile")], "proof": [{"evidence_id": E[0], "claim": "Compose service backend"}],
         "evidence_count": 1, "context_id": ctx["id"], "detail": "Compose service", "reference": "backend:latest"},
        {"id": "compose:c2VydmljZTpkYg", "kind": "datastore", "name": "db", "adapter": "compose", "owned_paths": [],
         "proof": [{"evidence_id": E[1]}], "evidence_count": 1, "context_id": ctx["id"], "detail": "Compose service",
         "technology": {"id": "postgresql", "label": "PostgreSQL", "basis": {"kind": "image_repository", "key": "postgres"}}},
        {"id": "compose:aW5ncmVzczpiYWNrZW5kOjgwMDA", "kind": "ingress", "name": "8000:8000", "adapter": "compose", "owned_paths": [],
         "proof": [{"evidence_id": E[4]}], "evidence_count": 1, "context_id": ctx["id"]},
        {"id": "fastapi:YXBwLm1haW4uYXBw", "kind": "component", "name": "app.main:app", "adapter": "fastapi",
         "owned_paths": [path(b"backend/app/main.py")], "proof": [{"evidence_id": E[5]}, {"evidence_id": E[6], "claim": "module file"}],
         "evidence_count": 2},
        {"id": "fastapi:YXBpX3JvdXRlcg", "kind": "interface", "name": "api_router", "adapter": "fastapi", "owned_paths": [],
         "proof": [{"evidence_id": E[5]}], "evidence_count": 1, "unresolved": "unresolved_destination"},
        {"id": "compose:c2VydmljZTpkYjpkZXBsb3k", "kind": "datastore", "name": "db", "adapter": "compose", "owned_paths": [],
         "proof": [{"evidence_id": E[1]}], "evidence_count": 1, "context_id": ctx_deploy["id"]},
    ]
    ent = {e["name"] + ("@deploy" if e["id"].endswith("k") and e["kind"] == "datastore" else ""): e["id"] for e in entities}
    relations = [
        {"family": "contains", "source": ent["full-stack-fastapi-template"], "target": ent["backend"] if False else "structure:ZGlyOmJhY2tlbmQ",
         "adapter": "structure", "proof": [], "evidence_count": 0, "conditions": []},
        {"family": "contains", "source": "compose:c2VydmljZTpiYWNrZW5k", "target": "compose:aW5ncmVzczpiYWNrZW5kOjgwMDA",
         "adapter": "compose", "proof": [{"evidence_id": E[4]}], "evidence_count": 1, "conditions": []},
        {"family": "contains", "source": "compose:c2VydmljZTpiYWNrZW5k", "target": "fastapi:YXBwLm1haW4uYXBw",
         "adapter": "binding", "proof": [{"evidence_id": E[0]}], "evidence_count": 1, "conditions": []},
        {"family": "configured_endpoint", "source": "compose:c2VydmljZTpiYWNrZW5k", "target": "compose:c2VydmljZTpkYg",
         "adapter": "compose", "proof": [{"evidence_id": E[2], "claim": "DATABASE_URL names service db"}], "evidence_count": 1,
         "context_id": ctx["id"], "label": "DATABASE_URL", "protocol": "postgresql", "conditions": []},
        {"family": "starts_after", "source": "compose:c2VydmljZTpiYWNrZW5k", "target": "compose:c2VydmljZTpkYg",
         "adapter": "compose", "proof": [{"evidence_id": E[3]}], "evidence_count": 3, "context_id": ctx["id"],
         "label": "service_healthy", "conditions": []},
        {"family": "registers", "source": "fastapi:YXBwLm1haW4uYXBw", "target": "fastapi:YXBpX3JvdXRlcg",
         "adapter": "fastapi", "proof": [{"evidence_id": E[5]}], "evidence_count": 1, "label": "/api/v1",
         "conditions": [{"kind": "environment_equals", "subject": "FASTAPI_ENV", "value": "development", "negated": False},
                        {"kind": "expression", "subject": "settings.API_V1_STR is literal", "negated": False}]},
    ]
    coverage = [
        {"entity_id": "compose:c2VydmljZTpiYWNrZW5k", "adapter": "compose", "status": "partial", "declarations": 6, "relations": 4,
         "notes": [{"code": "unresolved_destination", "message": "SMTP_HOST is symbolic in compose.yml", "path": compose,
                    "subject_id": "compose:c2VydmljZTpiYWNrZW5k", "evidence_ids": [E[2]]},
                   {"code": "ignore_rule_repository_local", "message": "Repository-local ignore rules only", "evidence_ids": []}],
         "omitted_notes": 0},
    ]
    occurrences = [
        {"entity_id": "compose:c2VydmljZTpiYWNrZW5k", "context_id": ctx["id"]},
        {"entity_id": "compose:aW5ncmVzczpiYWNrZW5kOjgwMDA", "context_id": ctx["id"], "parent_entity_id": "compose:c2VydmljZTpiYWNrZW5k"},
        {"entity_id": "compose:c2VydmljZTpkYg", "context_id": ctx["id"]},
    ]
    pub = {
        "schema": "atlas.architecture-publication", "schema_version": 1,
        "project_id": "0b7c35a2-8d3e-4f53-9a51-0c9c2f1e6d44", "generation": 7, "tier": "full",
        "profile": {"id": "default", "version": 1},
        "input_fingerprint": sha(b"input fingerprint"), "semantic_revision": "", "publication_id": "",
        "adapters": [{"id": a, "version": v} for a, v in [("atlas", 1), ("binding", 1), ("compose", 1), ("fastapi", 1), ("structure", 1), ("catalog", 3)]],
        "entities": entities, "relations": relations, "evidence": ev, "contexts": [ctx, ctx_deploy],
        "coverage": coverage, "occurrences": occurrences,
    }
    return canonicalize(pub)


# --- mutations ---------------------------------------------------------------

def rename_entity(pub, old, new):
    for e in pub["entities"]:
        if e["id"] == old:
            e["id"] = new
    for r in pub["relations"]:
        for key in ("source", "target"):
            if r[key] == old:
                r[key] = new
    for o in pub["occurrences"]:
        for key in ("entity_id", "parent_entity_id"):
            if o.get(key) == old:
                o[key] = new
    for c in pub["coverage"]:
        if c["entity_id"] == old:
            c["entity_id"] = new
        for n in c["notes"]:
            if n.get("subject_id") == old:
                n["subject_id"] = new


def find(pub, collection, **match):
    return next(r for r in pub[collection] if all(r.get(k) == v for k, v in match.items()))


def mutate(name, code, change, recanon=True, rehash_only=False):
    pub = base_publication()
    change(pub)
    if recanon:
        canonicalize(pub)
    elif rehash_only:
        rehash(pub)
    return name, code, canon(pub)


def raw(name, code, transform):
    return name, code, transform(canon(base_publication()))


def set_field(collection, match, key, value):
    def change(pub):
        find(pub, collection, **match)[key] = value
    return change


def vectors():
    base = canon(base_publication())
    out = [("valid-base", "valid", base)]
    backend = {"name": "backend", "kind": "application"}

    def nfc_nfd_conditions(pub):
        # Canonically equivalent but byte-distinct text: both are kept, NFD sorts first.
        find(pub, "relations", family="registers")["conditions"] += [
            {"kind": "expression", "subject": "caf\u00e9", "negated": False},
            {"kind": "expression", "subject": "cafe\u0301", "negated": False}]
    out.append(mutate("valid-nfc-nfd-conditions", "valid", nfc_nfd_conditions))
    out.append(mutate("valid-zwj-name", "valid", set_field("entities", backend, "detail", "man\u200dwoman service")))
    out.append(mutate("valid-soft-hyphen", "valid", set_field("entities", backend, "detail", "back\u00adend")))
    out.append(mutate("valid-redacted-url", "valid", set_field("relations", {"family": "configured_endpoint"}, "label", "postgresql://db:5432/app")))
    out.append(mutate("valid-host-rule", "valid", set_field("relations", {"family": "configured_endpoint"}, "label", "Host(`${DOMAIN:-localhost}`)")))

    # Lexical stage.
    out.append(raw("bom", "malformed_json", lambda b: b"\xef\xbb\xbf" + b))
    out.append(raw("raw-nul", "malformed_json", lambda b: b.replace(b'"backend"', b'"back\x00end"', 1)))
    out.append(raw("invalid-utf8", "malformed_json", lambda b: b.replace(b'"backend"', b'"back\xffend"', 1)))
    out.append(raw("unpaired-surrogate", "malformed_json", lambda b: b.replace(b'"Compose service"', b'"Compose \\ud800service"', 1)))
    out.append(raw("trailing-garbage", "malformed_json", lambda b: b + b"x"))
    out.append(raw("deep-nesting", "malformed_json", lambda b: b.replace(b'"profiles":["prod"]', b'"profiles":' + b"[" * 17 + b"]" * 17, 1)))
    out.append(raw("float-integer", "invalid_value", lambda b: b.replace(b'"generation":7', b'"generation":7.0', 1)))
    out.append(raw("exponent-integer", "invalid_value", lambda b: b.replace(b'"generation":7', b'"generation":7e0', 1)))
    out.append(raw("negative-zero", "invalid_value", lambda b: b.replace(b'"generation":7', b'"generation":-0', 1)))
    out.append(raw("leading-zero", "invalid_value", lambda b: b.replace(b'"generation":7', b'"generation":07', 1)))
    out.append(raw("too-big-integer", "invalid_value", lambda b: b.replace(b'"generation":7', b'"generation":9007199254740992', 1)))
    out.append(raw("null-optional", "invalid_value", lambda b: b.replace(b'"detail":"Compose service","evidence_count":1,"id":"compose:c2VydmljZTpiYWNrZW5k"', b'"detail":null,"evidence_count":1,"id":"compose:c2VydmljZTpiYWNrZW5k"', 1)))
    out.append(raw("duplicate-key", "duplicate_field", lambda b: b.replace(b'"generation":7', b'"generation":7,"generation":7', 1)))
    out.append(raw("duplicate-key-escaped", "duplicate_field", lambda b: b.replace(b'"generation":7', b'"generation":7,"gener\\u0061tion":7', 1)))

    out.append(raw("escape-plus-sign", "malformed_json", lambda b: b.replace(b'"Compose service"', b'"Compose \\u+041service"', 1)))
    out.append(raw("struct-as-array", "invalid_value", lambda b: b.replace(b'"profile":{"id":"default","version":1}', b'"profile":["default",1]', 1)))

    # Envelope stage.
    # EN2: version 2 is read, so a version 1 document relabeled 2 fails its hashes.
    out.append(raw("schema-version-2", "hash_mismatch", lambda b: b.replace(b'"schema_version":1', b'"schema_version":2', 1)))
    out.append(raw("schema-version-2-unknown-field", "hash_mismatch", lambda b: b.replace(b'"schema_version":1', b'"schema_version":2,"zzz_future":1', 1)))
    out.extend(version_2_vectors())
    out.append(raw("schema-name", "unsupported_schema", lambda b: b.replace(b'"atlas.architecture-publication"', b'"atlas.architecture-other"', 1)))

    # Typed decode.
    out.append(raw("unknown-field", "unknown_field", lambda b: b.replace(b'"generation":7', b'"generation":7,"zzz":1', 1)))
    out.append(raw("unknown-nested-field", "unknown_field", lambda b: b.replace(b'"line_end":49', b'"line_end":49,"snippet":"x"', 1)))
    out.append(raw("missing-array", "missing_field", lambda b: _drop_key(b, b"occurrences")))
    out.append(raw("unknown-kind", "invalid_value", lambda b: b.replace(b'"kind":"datastore"', b'"kind":"database"', 1)))
    out.append(raw("wrong-type", "invalid_value", lambda b: b.replace(b'"generation":7', b'"generation":"7"', 1)))
    def many_proof(pub):
        sites = [{"path": path(b"compose.yml"), "digest": sha(b"compose bytes"), "start": 3000 + 10 * i, "end": 3005 + 10 * i,
                  "line_start": 100 + i, "line_end": 100 + i} for i in range(65)]
        for e in sites:
            e["id"] = evidence_id(e)
        pub["evidence"] += sites
        find(pub, "entities", **backend).update(proof=[{"evidence_id": e["id"]} for e in sites], evidence_count=65)
    out.append(mutate("too-many-proof", "too_many", many_proof))

    # Field grammar.
    out.append(mutate("id-wrong-adapter", "invalid_identifier", lambda p: rename_entity(p, "compose:c2VydmljZTpiYWNrZW5k", "fastapi:c2VydmljZTpiYWNrZW5k")))
    out.append(mutate("id-bad-character", "invalid_identifier", lambda p: rename_entity(p, "compose:c2VydmljZTpiYWNrZW5k", "compose:service/backend")))
    out.append(mutate("id-reserved-adapter", "invalid_identifier", lambda p: (p["adapters"].append({"id": "relation", "version": 1}),)))
    out.append(mutate("path-padding", "invalid_path", set_field("entities", backend, "owned_paths", [path(b"backend/app") + "=="])))
    out.append(mutate("path-plus", "invalid_path", set_field("evidence", {"line_start": 20}, "path", "a+b")))
    out.append(mutate("path-trailing-bits", "invalid_path", set_field("entities", backend, "owned_paths", ["QR"])))
    out.append(mutate("path-length-mod-4", "invalid_path", set_field("entities", backend, "owned_paths", ["Q"])))
    out.append(mutate("path-dotdot", "invalid_path", set_field("entities", backend, "owned_paths", [path(b"backend/../etc")])))
    out.append(mutate("path-absolute", "invalid_path", set_field("entities", backend, "owned_paths", [path(b"/etc/passwd")])))
    out.append(mutate("path-git", "invalid_path", set_field("entities", backend, "owned_paths", [path(b"backend/.GIT/config")])))
    out.append(mutate("root-elsewhere", "invalid_path", set_field("entities", {"name": "app.main:app"}, "owned_paths", [""])))
    out.append(mutate("valid-root-package", "valid", set_field("entities", backend, "owned_paths", [""])))
    out.append(mutate("text-control", "invalid_text", set_field("entities", backend, "name", "back\tend")))
    out.append(mutate("text-bidi", "invalid_text", set_field("entities", backend, "name", "back\u202eend")))
    out.append(mutate("text-line-separator", "invalid_text", set_field("entities", backend, "name", "back\u2028end")))
    out.append(mutate("text-leading-space", "invalid_text", set_field("entities", backend, "name", " backend")))
    out.append(mutate("text-empty-label", "invalid_text", set_field("relations", {"family": "configured_endpoint"}, "label", "")))
    out.append(mutate("text-too-long", "invalid_text", set_field("entities", backend, "name", "b" * 257)))
    out.append(mutate("credential-userinfo", "unredacted_credential", set_field("relations", {"family": "configured_endpoint"}, "label",
                                                                                 "postgresql://postgres:${POSTGRES_PASSWORD:?Variable not set}@db:5432/app")))
    out.append(mutate("credential-username-only", "unredacted_credential", set_field("entities", backend, "detail", "https://ghp_token@github.com/x")))
    out.append(mutate("credential-query", "unredacted_credential", set_field("entities", backend, "detail", "https://api.example/v1?Access_Token=abc")))
    out.append(mutate("credential-fragment", "unredacted_credential", set_field("entities", backend, "detail", "https://x.example/cb#id_token=abc")))
    out.append(mutate("credential-field", "unredacted_credential", set_field("entities", backend, "detail", "POSTGRES_PASSWORD: changethis")))
    out.append(mutate("credential-json-quoted", "unredacted_credential", set_field("entities", backend, "detail", '{"password": "hunter2"}')))
    out.append(mutate("credential-single-quoted", "unredacted_credential", set_field("entities", backend, "detail", "'api_key': 'sk-live-abc123'")))
    out.append(mutate("credential-interpolation-suffix", "unredacted_credential", set_field("relations", {"family": "configured_endpoint"}, "label", "PASSWORD=${X}hunter2")))
    out.append(mutate("valid-redacted-json", "valid", set_field("entities", backend, "detail", '"password": "<redacted>"')))
    out.append(mutate("credential-interpolation-default", "unredacted_credential", set_field("entities", backend, "detail", "password: ${POSTGRES_PASSWORD:-change me}")))
    out.append(mutate("valid-interpolated-required", "valid", set_field("entities", backend, "detail", "password: ${POSTGRES_PASSWORD:?Variable not set}")))
    out.append(mutate("valid-redacted-default", "valid", set_field("entities", backend, "detail", "password: ${POSTGRES_PASSWORD:-<redacted>}")))
    out.append(mutate("credential-condition", "unredacted_credential", lambda p: find(p, "relations", family="registers")["conditions"].__setitem__(
        0, {"kind": "environment_equals", "subject": "SECRET_KEY", "value": "changethis", "negated": False})))
    out.append(mutate("legacy-logical", "legacy_area", set_field("entities", {"kind": "source_group"}, "legacy_area_key", "logical:YmFja2VuZA")))
    out.append(mutate("legacy-on-application", "legacy_area", set_field("entities", backend, "legacy_area_key", "dir:YmFja2VuZA")))
    out.append(mutate("condition-value-missing", "invalid_value", lambda p: find(p, "relations", family="registers")["conditions"][0].pop("value")))
    out.append(mutate("condition-value-forbidden", "invalid_value", lambda p: find(p, "relations", family="registers")["conditions"][1].update(value="x")))
    out.append(mutate("unresolved-on-application", "invalid_value", set_field("entities", backend, "unresolved", "unresolved_destination")))
    group = {"kind": "source_group"}
    out.append(mutate("valid-file-counts", "valid", lambda p: find(p, "entities", **group).update(file_count=12, source_file_count=9)))
    out.append(mutate("file-counts-on-application", "invalid_value", lambda p: find(p, "entities", **backend).update(file_count=12, source_file_count=9)))
    out.append(mutate("file-count-alone", "invalid_value", set_field("entities", group, "file_count", 12)))
    out.append(mutate("source-files-over-files", "invalid_value", lambda p: find(p, "entities", **group).update(file_count=3, source_file_count=4)))
    out.append(mutate("evidence-empty-range", "invalid_value", set_field("evidence", {"line_start": 20}, "end", 600)))
    out.append(mutate("evidence-lines-reversed", "invalid_value", set_field("evidence", {"line_start": 51}, "line_end", 50)))
    out.append(mutate("evidence-count-below-proof", "invalid_value", set_field("entities", {"name": "app.main:app"}, "evidence_count", 1)))

    # Array rules.
    out.append(mutate("unsorted-records", "not_canonical", lambda p: p["entities"].reverse(), recanon=False, rehash_only=True))
    out.append(mutate("duplicate-record", "duplicate_identifier", lambda p: p["evidence"].insert(0, copy.deepcopy(p["evidence"][0])), recanon=False, rehash_only=True))
    out.append(mutate("unsorted-owned-paths", "not_canonical", set_field("entities", backend, "owned_paths", [path(b"backend/app"), path(b"backend/Dockerfile")]), recanon=False, rehash_only=True))
    out.append(mutate("repeated-proof", "not_canonical", lambda p: find(p, "entities", name="app.main:app").update(
        proof=[find(p, "entities", name="app.main:app")["proof"][0]] * 2)))
    out.append(mutate("repeated-input", "not_canonical", lambda p: find(p, "contexts", name="default")["inputs"].append(path(b"compose.yml"))))
    out.append(mutate("adapter-twice", "mixed_versions", lambda p: p["adapters"].append({"id": "compose", "version": 2})))

    # References and structure.
    out.append(mutate("dangling-target", "dangling_reference", set_field("relations", {"family": "configured_endpoint"}, "target", "compose:bm9wZQ")))
    out.append(mutate("dangling-evidence", "dangling_reference", lambda p: find(p, "entities", **backend)["proof"].__setitem__(0, {"evidence_id": "evidence:" + "0" * 64})))
    out.append(mutate("undeclared-adapter", "dangling_reference", lambda p: p["adapters"].remove(find(p, "adapters", id="fastapi"))))
    out.append(mutate("missing-proof", "missing_evidence", lambda p: find(p, "relations", family="configured_endpoint").update(proof=[], evidence_count=0)))
    out.append(mutate("missing-entity-proof", "missing_evidence", lambda p: find(p, "entities", **backend).update(proof=[], evidence_count=0)))
    out.append(mutate("missing-context", "missing_context", lambda p: find(p, "relations", family="starts_after").pop("context_id")))
    out.append(mutate("context-mismatch", "context_mismatch", set_field("relations", {"family": "configured_endpoint"}, "target", "compose:c2VydmljZTpkYjpkZXBsb3k")))
    out.append(mutate("occurrence-foreign-context", "context_mismatch", lambda p: p["occurrences"].append(
        {"entity_id": "compose:c2VydmljZTpkYg", "context_id": "compose:Y29tcG9zZS5kZXBsb3kueW1s"})))
    out.append(mutate("containment-cycle", "containment_cycle", lambda p: p["relations"].append(
        {"family": "contains", "source": "fastapi:YXBwLm1haW4uYXBw", "target": "compose:c2VydmljZTpiYWNrZW5k", "adapter": "binding",
         "proof": [], "evidence_count": 0, "conditions": []})))
    out.append(mutate("two-containers", "multiple_containers", lambda p: p["relations"].append(
        {"family": "contains", "source": "compose:c2VydmljZTpkYg", "target": "fastapi:YXBwLm1haW4uYXBw", "adapter": "binding",
         "proof": [], "evidence_count": 0, "conditions": []})))
    out.append(mutate("contains-with-context", "invalid_value", set_field("relations", {"family": "contains", "adapter": "compose"}, "context_id", "compose:ZGVmYXVsdA")))
    out.append(mutate("repository-contains-application", "ownership_containment", lambda p: p["relations"].append(
        {"family": "contains", "source": "structure:cmVwb3NpdG9yeQ", "target": "compose:c2VydmljZTpkYg", "adapter": "structure",
         "proof": [], "evidence_count": 0, "conditions": []})))
    out.append(mutate("two-repositories", "repository_entity", set_field("entities", {"name": "app.main:app"}, "kind", "repository")))
    out.append(mutate("incompatible-negation", "incompatible_conditions", lambda p: find(p, "relations", family="registers")["conditions"].append(
        {"kind": "environment_equals", "subject": "FASTAPI_ENV", "value": "development", "negated": True})))
    out.append(mutate("incompatible-values", "incompatible_conditions", lambda p: find(p, "relations", family="registers")["conditions"].append(
        {"kind": "environment_equals", "subject": "FASTAPI_ENV", "value": "production", "negated": False})))
    out.append(mutate("structure-tier-routes", "tier_violation", lambda p: p.update(tier="structure")))
    out.append(mutate("two-default-contexts", "invalid_value", lambda p: find(p, "contexts", name="compose.deploy.yml").update(is_default=True, profiles=[])))

    # Remaining rules, one vector each.
    backend_id, db_id = "compose:c2VydmljZTpiYWNrZW5k", "compose:c2VydmljZTpkYg"
    default_ctx, deploy_ctx = "compose:ZGVmYXVsdA", "compose:Y29tcG9zZS5kZXBsb3kueW1s"
    out.append(mutate("project-id-uppercase", "invalid_identifier", lambda p: p.update(project_id=p["project_id"].upper())))
    out.append(mutate("digest-uppercase", "invalid_value", lambda p: p.update(input_fingerprint="sha256:" + "A" * 64)))
    out.append(mutate("profile-version-zero", "invalid_value", lambda p: p.update(profile={"id": "default", "version": 0})))
    out.append(mutate("adapter-version-too-big", "invalid_value", lambda p: find(p, "adapters", id="catalog").update(version=65536)))
    out.append(mutate("missing-atlas-adapter", "invalid_value", lambda p: p["adapters"].remove(find(p, "adapters", id="atlas"))))
    out.append(mutate("technology-id-uppercase", "invalid_identifier", lambda p: find(p, "entities", name="db", context_id=default_ctx)["technology"].update(id="PostgreSQL")))
    out.append(mutate("protocol-uppercase", "invalid_value", set_field("relations", {"family": "configured_endpoint"}, "protocol", "Postgres")))
    out.append(mutate("profile-name-invalid", "invalid_value", set_field("contexts", {"name": "compose.deploy.yml"}, "profiles", ["-prod"])))
    out.append(mutate("default-context-profiles", "invalid_value", set_field("contexts", {"name": "default"}, "profiles", ["dev"])))
    out.append(mutate("feature-without-slash", "invalid_value", lambda p: find(p, "relations", family="registers")["conditions"].append(
        {"kind": "feature_enabled", "subject": "unstable-index", "negated": False})))
    out.append(mutate("build-scope-unknown", "invalid_value", lambda p: find(p, "relations", family="registers")["conditions"].append(
        {"kind": "build_scope", "subject": "release", "negated": False})))
    out.append(mutate("environment-name-invalid", "invalid_value", lambda p: find(p, "relations", family="registers")["conditions"][0].update(subject="1ENV")))
    out.append(mutate("note-code-invalid", "invalid_value", lambda p: p["coverage"][0]["notes"][0].update(code="Unresolved")))
    out.append(mutate("omitted-notes-early", "invalid_value", lambda p: p["coverage"][0].update(omitted_notes=1)))
    out.append(mutate("unknown-tier", "invalid_value", lambda p: p.update(tier="partial")))
    out.append(raw("unknown-condition-field", "unknown_field", lambda b: b.replace(b'"negated":false', b'"negated":false,"weight":1', 1)))
    def huge_record(pub):
        sites = [{"path": path(b"compose.yml"), "digest": sha(b"compose bytes"), "start": 3000 + 10 * i, "end": 3005 + 10 * i,
                  "line_start": 100 + i, "line_end": 100 + i} for i in range(64)]
        for e in sites:
            e["id"] = evidence_id(e)
        pub["evidence"] += sites
        find(pub, "entities", **backend).update(proof=[{"evidence_id": e["id"], "claim": "c" * 250 + f"{i:03d}"[:3]} for i, e in enumerate(sites)],
                                                evidence_count=64, owned_paths=[path(b"backend/" + (b"%03d" % i) + b"x" * 700) for i in range(256)])
    out.append(mutate("record-over-256k", "too_large", huge_record))
    out.append(mutate("dangling-context", "dangling_reference", set_field("entities", backend, "context_id", "compose:bm9uZQ")))
    out.append(mutate("dangling-note-subject", "dangling_reference", lambda p: p["coverage"][0]["notes"][1].update(subject_id="relation:" + "1" * 64)))
    out.append(mutate("dangling-instantiated-by", "dangling_reference", set_field("contexts", {"name": "compose.deploy.yml"}, "instantiated_by", "compose:bm9uZQ")))
    out.append(mutate("dangling-occurrence-parent", "dangling_reference", lambda p: find(p, "occurrences", parent_entity_id=backend_id).update(parent_entity_id="compose:bm9uZQ")))
    out.append(mutate("occurrence-parent-elsewhere", "context_mismatch", lambda p: p["occurrences"].append(
        {"entity_id": "fastapi:YXBwLm1haW4uYXBw", "context_id": deploy_ctx, "parent_entity_id": backend_id})))
    out.append(mutate("occurrence-parent-cycle", "containment_cycle", lambda p: find(p, "occurrences", entity_id=backend_id, context_id=default_ctx).update(
        parent_entity_id="compose:aW5ncmVzczpiYWNrZW5kOjgwMDA")))
    out.append(mutate("context-parent-cycle", "containment_cycle", lambda p: (find(p, "contexts", name="default").update(parent_id=deploy_ctx),
                                                                              find(p, "contexts", name="compose.deploy.yml").update(parent_id=default_ctx))))
    out.append(mutate("self-containment", "containment_cycle", lambda p: p["relations"].append(
        {"family": "contains", "source": db_id, "target": db_id, "adapter": "compose", "proof": [], "evidence_count": 0, "conditions": []})))
    out.append(mutate("repository-as-member", "ownership_containment", lambda p: p["relations"].append(
        {"family": "contains", "source": "structure:ZGlyOmJhY2tlbmQ", "target": "structure:cmVwb3NpdG9yeQ", "adapter": "structure",
         "proof": [], "evidence_count": 0, "conditions": []})))
    out.append(mutate("source-group-not-covered", "ownership_containment", lambda p: (
        [r for r in p["relations"] if r["family"] == "contains" and r["target"] == "structure:ZGlyOmJhY2tlbmQ"][0].update(source=backend_id, adapter="binding"),)))
    out.append(mutate("repository-not-root", "repository_entity", set_field("entities", {"kind": "repository"}, "owned_paths", [path(b"backend")])))
    out.append(mutate("valid-path-only-evidence", "valid", lambda p: None))
    out.append(mutate("valid-raw-byte-path", "valid", lambda p: find(p, "entities", **backend)["owned_paths"].append(path(b"backend/\xff\xfe-raw"))))

    # Derived identifiers and hashes.
    out.append(mutate("relation-id-mismatch", "derived_id_mismatch", lambda p: find(p, "relations", family="registers").update(label="/api/v2"), recanon=False, rehash_only=True))
    out.append(mutate("evidence-id-mismatch", "derived_id_mismatch", set_field("evidence", {"line_start": 64}, "end", 1791), recanon=False, rehash_only=True))
    out.append(mutate("coverage-id-mismatch", "derived_id_mismatch", lambda p: p["coverage"][0].update(id="coverage:" + "2" * 64), recanon=False, rehash_only=True))
    out.append(mutate("occurrence-id-mismatch", "derived_id_mismatch", lambda p: p["occurrences"].sort(key=lambda o: o["id"]) or
                      p["occurrences"][-1].update(id="occurrence:" + "f" * 64), recanon=False, rehash_only=True))
    out.append(mutate("semantic-revision-mismatch", "hash_mismatch", lambda p: p.update(semantic_revision=sha(b"x")), recanon=False))
    out.append(mutate("publication-id-mismatch", "hash_mismatch", lambda p: p.update(publication_id=sha(b"y")), recanon=False))
    # Envelope fields are outside both hashes: changing them keeps the publication valid.
    out.append(mutate("valid-other-envelope", "valid", lambda p: p.update(project_id="ffffffff-0000-4000-8000-000000000000", generation=99,
                                                                            input_fingerprint=sha(b"another fingerprint"))))
    return out


def version_2_vectors():
    """EN2: a version 2 document with fields and values this version doesn't
    know, at every level; and what stays invalid in one."""
    import copy
    pub = base_publication()
    pub["schema_version"] = 2
    pub["future_collection"] = [{"id": "x", "weight": 3}]
    pub["profile"]["future"] = True
    component = find(pub, "entities", kind="component")
    component["kind"] = "workflow"
    component["future_score"] = 7
    find(pub, "entities", kind="datastore")["future_flags"] = ["a", "b"]
    registers = find(pub, "relations", family="registers")
    registers["confidence"] = 90
    registers["conditions"][-1]["future"] = {"nested": [1, 2]}
    find(pub, "relations", family="starts_after")["family"] = "awaits_health"
    deploy = find(pub, "contexts", is_default=False)
    deploy["kind"] = "nomad"
    deploy["future_region"] = "eu"
    pub["coverage"][0]["status"] = "deferred"
    pub["coverage"][0]["future_weight"] = 1
    pub["evidence"][0]["future_hint"] = "x"
    pub["occurrences"][0]["future"] = 1
    canonicalize(pub)
    out = [("valid-v2-extended", "valid", canon(pub))]
    def variant(name, code, change):
        other = copy.deepcopy(pub)
        change(other)
        out.append((name, code, canon(other)))
    # An unknown field counts in the hashes.
    variant("v2-unknown-field-tampered", "hash_mismatch",
            lambda p: find(p, "entities", kind="workflow").update(future_score=8))
    variant("v2-unknown-value-spelling", "invalid_value",
            lambda p: find(p, "entities", kind="workflow").update(kind="Work Flow"))
    variant("v2-unknown-tier", "invalid_value", lambda p: p.update(tier="deep"))
    variant("schema-version-3", "unsupported_schema", lambda p: p.update(schema_version=3))
    # EN2 review: every key a lowercase identifier (Unicode-equivalent keys,
    # which Swift merges, can't occur), and each record within 256 KiB with
    # its unknown fields.
    variant("v2-key-spelling", "unknown_field",
            lambda p: find(p, "entities", kind="workflow").update({"Future": 1}))
    variant("v2-key-unicode", "unknown_field",
            lambda p: find(p, "entities", kind="workflow").update({"caf\u00e9": 1, "cafe\u0301": 2}))
    variant("v2-record-too-large", "too_large",
            lambda p: find(p, "entities", kind="workflow").update(future_text="x" * (256 * 1024)))
    # EN2's second review: the rest (the header the runtime serves) too.
    variant("v2-header-too-large", "too_large", lambda p: p.update(future_text="x" * (256 * 1024)))
    # The longest key.
    longest = copy.deepcopy(pub)
    find(longest, "entities", kind="workflow")["k" * 64] = 1
    canonicalize(longest)
    out.append(("v2-key-64", "valid", canon(longest)))
    variant("v2-key-65", "unknown_field", lambda p: find(p, "entities", kind="workflow").update({"k" * 65: 1}))
    return out


def _drop_key(data: bytes, key: bytes) -> bytes:
    marker = b',"' + key + b'":'
    start = data.index(marker)
    depth, i = 0, start + len(marker)
    while True:
        c = data[i:i + 1]
        if c in (b"[", b"{"):
            depth += 1
        elif c in (b"]", b"}"):
            depth -= 1
            if depth == 0:
                return data[:start] + data[i + 1:]
        i += 1


# --- the JSON Schema (EN2) -------------------------------------------------

def conforms(value, node, defs, strict, at="$"):
    """The first way `value` falls outside `node` (a subset of JSON Schema:
    $ref, anyOf, const, enum, type, minimum/maximum, pattern, maxItems,
    required, properties), or None. `strict` (version 1): no unlisted field,
    and an open enumeration's known values only."""
    import re
    if "$ref" in node:
        return conforms(value, defs[node["$ref"].rsplit("/", 1)[1]], defs, strict, at)
    if "anyOf" in node:
        errors = [conforms(value, option, defs, strict, at) for option in node["anyOf"][:1 if strict else None]]
        return None if None in errors else errors[0]
    if "const" in node and value != node["const"]:
        return f"{at}: {value!r} is not {node['const']!r}"
    if "enum" in node and value not in node["enum"]:
        return f"{at}: {value!r} is not one of {node['enum']}"
    kind = node.get("type")
    python = {"object": dict, "array": list, "string": str, "boolean": bool, "integer": int}
    if kind and (not isinstance(value, python[kind]) or (kind != "boolean" and isinstance(value, bool))):
        return f"{at}: not a {kind}"
    if kind == "integer" and not node.get("minimum", 0) <= value <= node.get("maximum", value):
        return f"{at}: {value} out of range"
    if kind == "string" and "pattern" in node and not re.fullmatch(node["pattern"], value):
        return f"{at}: {value!r} doesn't match {node['pattern']}"
    if kind == "array":
        if len(value) > node.get("maxItems", len(value)):
            return f"{at}: more than {node['maxItems']} items"
        for index, item in enumerate(value):
            if (error := conforms(item, node.get("items", {}), defs, strict, f"{at}[{index}]")) is not None:
                return error
    if kind == "object":
        for key in node.get("required", []):
            if key not in value:
                return f"{at}: missing {key}"
        properties = node.get("properties", {})
        for key, item in value.items():
            if key in properties:
                if (error := conforms(item, properties[key], defs, strict, f"{at}.{key}")) is not None:
                    return error
            elif strict:
                return f"{at}: {key} isn't in the schema"
    return None


def schema_errors(items):
    """Every valid vector conforms to the schema (version 1 strictly), and
    the schema's value lists are the model's."""
    import re
    schema = json.loads(SCHEMA.read_text())
    errors = []
    for name, code, data in items:
        if code != "valid":
            continue
        document = json.loads(data)
        error = conforms(document, schema, schema["$defs"], document["schema_version"] == 1)
        if error:
            errors.append(f"{name}: {error}")
    model = (ROOT / "Runtime/src/architecture/model.rs").read_text()
    wanted = {tuple(sorted(re.findall(r'=> "(\w+)"', body)))
              for body in re.findall(r"(?:open_)?names!\(\w+ \{(.*?)\}\);", model, re.S)}
    found = set()
    def walk(node):
        if isinstance(node, dict):
            if isinstance(node.get("enum"), list) and all(isinstance(v, str) for v in node["enum"]):
                found.add(tuple(sorted(node["enum"])))
            for child in node.values():
                walk(child)
        elif isinstance(node, list):
            for child in node:
                walk(child)
    walk(schema)
    if found != wanted:
        errors.append(f"the schema's value lists aren't the model's: {sorted(found ^ wanted)}")
    return errors


def main():
    check = "--check" in sys.argv
    items = vectors()
    names = [n for n, _, _ in items]
    assert len(names) == len(set(names)), "duplicate vector names"
    base = items[0][2]
    unchanged = [n for n, code, data in items[1:] if code != "valid" and data == base]
    assert not unchanged, f"mutations that did not apply: {unchanged}"
    manifest = {"schema": "atlas.architecture-vectors", "schema_version": 1,
                "vectors": [{"file": f"{n}.json", "expect": c} for n, c, _ in items]}
    files = {f"{n}.json": data for n, _, data in items}
    files["manifest.json"] = json.dumps(manifest, indent=1).encode() + b"\n"
    if errors := schema_errors(items):
        print("the schema and the vectors disagree:", *errors, sep="\n  ")
        return 1
    if check:
        stale = [f for f, data in files.items() if not (OUT / f).exists() or (OUT / f).read_bytes() != data]
        extra = sorted(p.name for p in OUT.glob("*.json") if p.name not in files)
        if stale or extra:
            print("vectors out of date:", stale, extra)
            return 1
        print(f"{len(items)} vectors up to date")
        return 0
    OUT.mkdir(parents=True, exist_ok=True)
    for old in OUT.glob("*.json"):
        if old.name not in files:
            old.unlink()
    for f, data in files.items():
        (OUT / f).write_bytes(data)
    print(f"wrote {len(items)} vectors to {OUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
