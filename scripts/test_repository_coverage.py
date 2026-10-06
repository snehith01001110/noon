#!/usr/bin/env python3
"""G10-H1: feature coverage across synthetic repos; no provider or repo code runs.

Run after building the runtime. Reports contain synthetic relative paths only.
Expected results live in repository_corpus.py and are never updated from output.
"""
import argparse
import base64
from collections import Counter
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import subprocess
import sys
import time
import unittest

import repository_corpus as corpus
import test_graph_index
import test_runtime
import test_web_graph


def decode_identity(identity):
    token = identity.split(":", 2)[2]
    return base64.urlsafe_b64decode(token + "=" * (-len(token) % 4)).decode()


def normalized_records(records):
    normalized = []
    for record in records:
        proof = [decode_identity(p) for p in record.get("configuration_file_ids", [])]
        if record.get("module_evidence_file_id"):
            proof.append(decode_identity(record["module_evidence_file_id"]))
        normalized.append(dict(
            source=decode_identity(record["source_file_id"]),
            target=decode_identity(record["target_file_id"]),
            kind=record["edge_kind"], resolver=record["resolver_kind"],
            source_location=record["source_location"],
            target_location=record.get("target_location"),
            proof=sorted(set(proof)),
        ))
    return sorted(normalized, key=lambda r: json.dumps(r, sort_keys=True))


class RepositoryCoverageTests(unittest.TestCase):
    setUpRuntime = test_runtime.RuntimeTests.setUp
    tearDownRuntime = test_runtime.RuntimeTests.tearDown
    git = test_runtime.RuntimeTests.git
    graph = test_graph_index.GraphIndexTests.graph
    ready = test_graph_index.GraphIndexTests.ready
    restart = test_graph_index.GraphIndexTests.restart
    write = test_web_graph.WebGraphTests.write
    launch = test_runtime.RuntimeTests.launch
    state = test_runtime.RuntimeTests.state
    output = test_runtime.RuntimeTests.output
    wait_state = test_runtime.RuntimeTests.wait_state
    rows = []

    def setUp(self):
        self.setUpRuntime()
        self.row = {"test": self._testMethodName, "measurements": {}, "checks": []}
        self.rows.append(self.row)

    def tearDown(self):
        self.tearDownRuntime()

    def install(self, profile):
        self.row.update(profile=profile.name, capability_tier=profile.tier,
                        known_gaps=list(profile.gaps), required_diagnostics=list(profile.required_diagnostics))
        self.row["expectations"] = {
            "membership": {p: area for p, (area, _) in profile.files.items()},
            "relations": [vars(r) for r in profile.relations],
            "forbidden": profile.forbidden,
        }
        for path, (_, content) in profile.files.items():
            self.write(path, content)
        for path, content in profile.ignored.items():
            self.write(path, content)
        self.git("add", ".")
        self.git("commit", "--allow-empty", "-qm", "synthetic coverage fixture")
        self.assertFalse((self.repo/"executed").exists())

    def membership(self, graph):
        result = {}
        for area in graph["areas"]:
            self.assertEqual(area["kind"], "directory")
            key = decode_identity(area["id"])
            count = 0
            cursor = None
            seen = set()
            while True:
                params = dict(id=self.project, schema_version=2, revision=graph["revision"],
                              area_id=area["id"], limit=37)
                if cursor:
                    params["cursor"] = cursor
                page = self.client.call("project.graph.files", params)
                self.assertEqual(page["total_count"], area["file_count"])
                for file in page["files"]:
                    path = decode_identity(file["id"])
                    self.assertEqual(path, file["path"])
                    self.assertNotIn(path, result, "file appears in more than one primary area")
                    result[path] = key
                    count += 1
                next_cursor = page["next_cursor"]
                if next_cursor:
                    self.assertNotIn(next_cursor, seen, "membership cursor repeats")
                    seen.add(next_cursor)
                cursor = next_cursor
                if not cursor:
                    break
            self.assertEqual(count, area["file_count"])
        self.assertEqual(len(result), graph["file_count"])
        return result

    def records(self, graph):
        return [dict(record, edge_kind=edge["kind"])
                for edge in graph["edges"] for record in self.records_for_edge(graph, edge)]

    def assert_relations(self, expected, actual, forbidden=()):
        # A multiset catches duplicated and unexpected references, even in one area.
        project = lambda r: (r["source"], r["target"], r["kind"], r["resolver"], r["source_location"]["line"])
        want = Counter((r.source, r.target, r.kind, r.resolver, r.line) for r in expected)
        self.assertEqual(Counter(project(r) for r in actual), want)
        for relation in expected:
            matches = [r for r in actual if project(r) == (relation.source, relation.target, relation.kind, relation.resolver, relation.line)]
            for record in matches:
                if relation.column is not None:
                    self.assertEqual(record["source_location"]["column"], relation.column)
                self.assertEqual(set(record["proof"]), set(relation.proof))
                location = record["target_location"]
                if relation.target_location:
                    self.assertEqual(location, dict(zip(("line", "column"), relation.target_location)))
                else:
                    self.assertIsNone(location)
        pairs = {(r["source"], r["target"]) for r in actual}
        self.assertFalse(pairs.intersection(forbidden), "forbidden connection was fabricated")

    def verify_profile(self, profile, graph):
        membership = self.membership(graph)
        records = normalized_records(self.records(graph))
        codes = {d["code"] for d in graph["diagnostics"]}
        # Save observations before asserting; failures remain visible in the report.
        self.row["observed"] = dict(
            file_count=graph["file_count"], area_count=len(graph["areas"]),
            runtime_coverage=graph["coverage"], diagnostics=graph["diagnostics"],
            membership=membership, relations=records,
        )
        self.assertEqual(membership, {p: area for p, (area, _) in profile.files.items()})
        self.row["checks"].append("exact inventory and primary membership")
        self.assert_relations(profile.relations, records, profile.forbidden)
        self.row["checks"].append("exact located relationships, proof and forbidden edges")
        self.assertTrue(set(profile.required_diagnostics) <= codes, str(codes))
        self.row["checks"].append("required omission diagnostics")
        if profile.tier == "inventory_only":
            self.assertEqual(records, [])
            self.assertEqual(graph["coverage"], "inventory_only")
        # Validate all evidence against this generation's file/area ownership.
        for edge in graph["edges"]:
            for record in self.records_for_edge(graph, edge):
                self.assertEqual(membership[decode_identity(record["source_file_id"])], decode_identity(edge["source_area_id"]))
                self.assertEqual(membership[decode_identity(record["target_file_id"])], decode_identity(edge["target_area_id"]))
        return membership, records

    def records_for_edge(self, graph, edge):
        cursor = None
        seen = set()
        records = []
        while True:
            params = dict(id=self.project, schema_version=2, revision=graph["revision"], edge_id=edge["id"], limit=37)
            if cursor:
                params["cursor"] = cursor
            page = self.client.call("project.graph.evidence", params)
            records.extend(page["evidence"])
            cursor = page["next_cursor"]
            if not cursor:
                break
            self.assertNotIn(cursor, seen, "evidence cursor repeats")
            seen.add(cursor)
        self.assertEqual(len(records), edge["evidence_count"])
        return records

    def measure(self, label, operation):
        start = time.monotonic()
        value = operation()
        self.row["measurements"][label + "_wall_ms"] = round((time.monotonic() - start) * 1000, 3)
        return value

    def exercise(self, profile, audit_git=True):
        self.install(profile)
        before = self.git("status", "--porcelain")
        index = (self.repo/".git/index").read_bytes()
        cold = self.measure("cold_overview", self.ready)
        self.row["measurements"]["published_last_scan"] = cold["index_state"]["last_scan"]
        try:
            self.row["measurements"]["runtime_rss_sample_kib"] = int(subprocess.check_output(
                ["/bin/ps", "-o", "rss=", "-p", str(self.client.process.pid)], text=True).strip())
        except (OSError, ValueError, subprocess.CalledProcessError):
            self.row["measurements"]["runtime_rss_sample_kib"] = None
        inventory, records = self.verify_profile(profile, cold)
        warm = self.measure("warm_overview", self.ready)
        self.row["measurements"]["warm_published_last_scan"] = warm["index_state"]["last_scan"]
        self.assertEqual(warm["revision"], cold["revision"])
        self.assertEqual(self.membership(warm), inventory)
        self.assertEqual(normalized_records(self.records(warm)), records)
        self.row["checks"].append("warm generation and cached detail consistency")
        if audit_git:
            self.assertEqual(self.git("status", "--porcelain"), before)
        self.assertEqual((self.repo/".git/index").read_bytes(), index)
        for path, (_, content) in profile.files.items():
            self.assertEqual((self.repo/path).read_bytes(), content if isinstance(content, bytes) else content.encode())
        self.assertFalse((self.repo/"executed").exists())
        self.row["checks"].append("source/index/status unchanged" if audit_git else "source/index unchanged; post-scan git status omitted before cache measurement")
        return cold

    def test_variant_malformed_and_unusual_paths(self):
        self.exercise(corpus.malformed_profile())

    def test_variant_asset_only_and_extensionless(self):
        p = corpus.profile("asset-only", "inventory_only", {
            "assets/data.bin": ("assets", b"\x00\xffbinary"),
            "NOTICE": (".", "extensionless\n"),
            "docs/guide.md": ("docs", "# Documents\n"),
        }, gaps=("No code dependency analysis is applicable to this resource/document fixture.",))
        self.exercise(p)

    def test_variant_flat_cycle_deep_and_disconnected(self):
        deep_path = "assets/" + "/".join(f"level{n}" for n in range(24)) + "/note.txt"
        p = corpus.profile("flat-cycle-deep-disconnected", "verified_static_subset", {
            "main.py": (".", "import model\n"),
            "model.py": (".", "class Model: pass\n"),
            "main.js": (".", "import './lib/a.js';\n"),
            "lib/a.js": ("lib", "import '../main.js';\n"),
            "quiet/notes.md": ("quiet", "No connections.\n"),
            deep_path: ("assets", "deep inventory\n"),
        }, relations=(
            corpus.Relation("main.py", "model.py", "import", "python_static_import", column=8),
            corpus.Relation("main.js", "lib/a.js", "import", "relative_explicit", column=8),
            corpus.Relation("lib/a.js", "main.js", "import", "relative_explicit", column=8),
        ), forbidden=(("quiet/notes.md", "main.js"),), gaps=("Directory depth and cyclic imports do not imply connections to disconnected resources.",))
        self.exercise(p)

    def test_variant_unconfigured_python_src_is_an_explicit_gap(self):
        p = corpus.profile("unconfigured-python-src", "analysis_partial", {
            "src/pkg/__init__.py": ("src/pkg", ""),
            "src/pkg/model.py": ("src/pkg", "class Model: pass\n"),
            "main.py": (".", "import pkg.model\n"),
        }, forbidden=(("main.py", "src/pkg/model.py"),),
            required_diagnostics=("python_unresolved_imports",),
            gaps=("Without supported package configuration, Python's src search root is not assumed; the import is unresolved.",))
        self.exercise(p)

    def test_variant_ignored_symlink_and_gitlink(self):
        p = corpus.profile("excluded-and-nonregular", "verified_static_subset", {
            ".gitignore": (".", "generated/\n"),
            "app/main.js": ("app", "import '../generated/hidden.js';\nimport '../lib/link.js';\nimport '../vendor/private.js';\n"),
        }, ignored={"generated/hidden.js": "export default 1;\n"},
            gaps=("Ignored files, symlink targets and submodule contents are not traversed.",))
        self.install(p)
        outside = self.root/"outside.js"
        outside.write_text("export default 'outside-secret';\n")
        (self.repo/"lib").mkdir()
        (self.repo/"lib/link.js").symlink_to(outside)
        self.git("update-index", "--add", "--cacheinfo", "160000," + self.git("rev-parse", "HEAD") + ",vendor")
        (self.repo/"vendor").mkdir()
        (self.repo/"vendor/private.js").write_text("export default 1;\n")
        graph = self.ready()
        membership = self.membership(graph)
        self.assertEqual(membership, {**{path: area for path, (area, _) in p.files.items()}, "lib/link.js": "lib", "vendor": "."})
        self.assertEqual(self.records(graph), [])
        self.assertIn("submodule_contents_unavailable", {d["code"] for d in graph["diagnostics"]})
        outside.write_text("changed outside target\n")
        (self.repo/"vendor/private.js").write_text("changed submodule content\n")
        self.assertEqual(graph["revision"], self.ready()["revision"])
        self.row["observed"] = dict(file_count=graph["file_count"], membership=membership, relations=[], diagnostics=graph["diagnostics"])
        self.row["checks"].append("ignored exclusions; symlink/gitlink inventory without target reads")

    def test_variant_mixed_incremental_config_rename_ignore_restart(self):
        p = next(p for p in corpus.profiles() if p.name == "mixed-monorepo")
        # git status can create index locks and trigger a conservative full rescan.
        # Avoid that probe immediately before measuring a source-only edit.
        first = self.exercise(p, audit_git=False)
        old = normalized_records(self.records(first))
        source = self.repo/"apps/one/main.py"
        stamp = source.stat()
        source.write_text("import shared\n")
        os.utime(source, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        changed = self.measure("source_edit", lambda: self.ready(first["revision"]))
        self.row["measurements"]["source_edit_scan"] = changed["index_state"]["last_scan"]
        remaining = tuple(r for r in p.relations if r.source != "apps/one/main.py")
        local = tuple(r for r in remaining if r.kind == "commonjs_require")
        self.assert_relations(remaining, normalized_records(self.records(changed)))
        self.assertEqual(normalized_records(self.records(first)), old)
        self.assertGreaterEqual(changed["index_state"]["last_scan"]["reused_files"], first["file_count"] - 1)
        self.assertLessEqual(changed["index_state"]["last_scan"]["read_files"], 1)
        self.row["checks"].append("restored-mtime source edit and immutable prior evidence")
        self.write("packages/model/package.json", '{"name":"@fixture/model","exports":{"import":"./src/Store.ts"}}')
        configured = self.measure("config_edit", lambda: self.ready(changed["revision"]))
        self.assert_relations(local, normalized_records(self.records(configured)))
        self.assertIn("web_package_exports_unsupported", {d["code"] for d in configured["diagnostics"]})
        self.write("packages/model/package.json", p.files["packages/model/package.json"][1])
        restored = self.ready(configured["revision"])
        self.assert_relations(remaining, normalized_records(self.records(restored)))
        self.assertEqual(normalized_records(self.records(changed)), normalized_records(self.records(restored)))
        self.row["checks"].append("config invalidation and retained unchanged extraction")
        self.git("mv", "packages/model/src/Store.ts", "packages/model/src/Moved.ts")
        renamed = self.ready(restored["revision"])
        self.assert_relations(local, normalized_records(self.records(renamed)))
        self.write("packages/model/package.json", '{"name":"@fixture/model","exports":"./src/Moved.ts"}')
        retargeted = self.ready(renamed["revision"])
        retargeted_import = next(r for r in self.records(retargeted) if r['edge_kind'] == 'import')
        self.assertEqual(decode_identity(retargeted_import["target_file_id"]), "packages/model/src/Moved.ts")
        self.write(".gitignore", "packages/model/src/Moved.ts\n")
        # A tracked file remains eligible despite .gitignore; explicitly untrack it.
        self.git("rm", "--cached", "packages/model/src/Moved.ts")
        ignored = self.ready(retargeted["revision"])
        self.assert_relations(local, normalized_records(self.records(ignored)))
        self.assertNotIn("packages/model/src/Moved.ts", self.membership(ignored))
        self.row["checks"].append("rename, manifest retarget and ignore invalidation")
        self.restart()
        restarted = self.measure("restart_overview", self.ready)
        self.assertEqual(restarted["revision"], ignored["revision"])
        self.assertTrue(restarted["index_state"]["recovered_from_disk"])
        self.assertEqual(self.membership(restarted), self.membership(ignored))
        self.assert_relations(local, normalized_records(self.records(restarted)))
        self.row["checks"].append("durable cache restart and retained membership")

    def test_variant_bounded_large_live_control_and_failed_scan(self):
        p = corpus.large_profile()
        graph = self.exercise(p)
        session, _ = self.launch('marker=corpus-continuity; printf "ready:%s:%s\\n" "$$" "$marker"; while read -r reply; do printf "reply:%s:%s:%s\\n" "$$" "$marker" "$reply"; done')
        before = self.wait_state(session["id"], {"running"})
        deadline = time.monotonic() + 3
        marker = None
        while time.monotonic() < deadline:
            marker = re.search(rb"ready:(\d+):corpus-continuity", self.output(session["id"]))
            if marker:
                break
            time.sleep(.03)
        self.assertIsNotNone(marker)
        pid = int(marker[1])
        # Pipeline forced indexing and PTY input over the same real bridge.
        requests = [
            ("project.graph", dict(id=self.project, schema_version=2, refresh=True)),
            ("session.input", dict(id=session["id"], data=base64.b64encode(b"during-index\n").decode())),
        ]
        ids = []
        start = time.monotonic()
        for method, params in requests:
            self.client.counter += 1
            identity = str(self.client.counter)
            ids.append(identity)
            self.client.process.stdin.write(json.dumps(dict(version=1, id=identity, method=method, params=params)).encode() + b"\n")
        self.client.process.stdin.flush()
        responses = {}
        for _ in requests:
            response = self.client.messages.get(timeout=12)
            self.assertIsNotNone(response)
            self.assertNotIn("error", response)
            responses[response["id"]] = response["result"]
            if response["id"] == ids[1]:
                self.row["measurements"]["concurrent_input_ack_ms"] = round((time.monotonic() - start) * 1000, 3)
        self.assertEqual(set(responses), set(ids))
        self.assertEqual(normalized_records(self.records(responses[ids[0]])), normalized_records(self.records(graph)))
        deadline = time.monotonic() + 3
        expected_reply = b"reply:" + str(pid).encode() + b":corpus-continuity:during-index"
        while time.monotonic() < deadline and expected_reply not in self.output(session["id"]):
            time.sleep(.03)
        self.assertIn(expected_reply, self.output(session["id"]))
        os.kill(pid, 0)
        after = self.state(session["id"])
        for key in ("id", "workspace", "branch", "base_commit", "state"):
            self.assertEqual(after[key], before[key])
        self.row["checks"].append("real PTY input, PID/marker and baseline preserved during indexing")
        # Inventory failure must keep its last usable generation and control path.
        old_records = normalized_records(self.records(graph))
        (self.repo/"lib/target.js").unlink()
        os.mkfifo(self.repo/"lib/target.js")
        stale = self.graph(refresh=True)
        self.assertEqual(stale["index_state"]["state"], "stale")
        self.assertEqual(stale["revision"], graph["revision"])
        self.assertIn("supports regular files", stale["index_state"]["error"])
        self.assertEqual(normalized_records(self.records(stale)), old_records)
        self.assertEqual(self.client.call("hello")["protocol_version"], 1)
        self.assertEqual(self.state(session["id"])["state"], "running")
        (self.repo/"lib/target.js").unlink()
        recovered = self.ready(graph["revision"])
        self.assertEqual(self.records(recovered), [])
        self.row["checks"].append("file parse budget, failed-scan retention and recovery")

    def test_expectations_reject_missing_extra_and_misdirected_evidence(self):
        self.row.update(profile="expectation-validator", capability_tier="harness_check", known_gaps=[])
        expected = (corpus.Relation("app/main.js", "lib/model.js", "import", "relative_explicit", column=8),)
        valid = dict(source="app/main.js", target="lib/model.js", kind="import", resolver="relative_explicit",
                     source_location=dict(line=1, column=8), target_location=None, proof=[])
        self.assert_relations(expected, [valid])
        for corrupted in ([], [valid, valid], [dict(valid, target="other/model.js")],
                          [dict(valid, source_location=dict(line=1, column=9))], [dict(valid, proof=["unrelated.json"])]):
            with self.assertRaises(AssertionError):
                self.assert_relations(expected, corrupted)
        self.row["checks"].append("validator rejects omissions, duplicates, wrong target/location/proof")


for fixture_profile in corpus.profiles():
    def run_profile(self, profile=fixture_profile):
        self.exercise(profile)
    setattr(RepositoryCoverageTests, "test_profile_" + fixture_profile.name.replace("-", "_"), run_profile)


class CoverageResult(unittest.TextTestResult):
    def startTest(self, test):
        self.started = time.monotonic()
        super().startTest(test)

    def record(self, test, status, error=None):
        row = getattr(test, "row", None)
        if row is None:
            row = {"test": test._testMethodName, "checks": [], "measurements": {}}
            test.row = row
            RepositoryCoverageTests.rows.append(row)
        row["status"] = status
        row["elapsed_ms"] = round((time.monotonic() - self.started) * 1000, 3)
        if error:
            # Exception summary only; raw traceback may include private absolute paths.
            message = str(error[1]).replace(str(getattr(test, "root", "<fixture>")), "<fixture>")
            row["failure"] = message

    def addSuccess(self, test):
        self.record(test, "passed")
        super().addSuccess(test)

    def addFailure(self, test, err):
        self.record(test, "failed", err)
        super().addFailure(test, err)

    def addError(self, test, err):
        self.record(test, "error", err)
        super().addError(test, err)


def write_reports(directory, result):
    directory.mkdir(parents=True, exist_ok=True)
    root = Path(__file__).resolve().parents[1]
    sha = lambda path: hashlib.sha256(path.read_bytes()).hexdigest()
    binary = test_runtime.BINARY.resolve()
    report = {
        "schema_version": 1, "task": "G10-H1", "observed_at": datetime.now(timezone.utc).isoformat(),
        "command": "python3 scripts/test_repository_coverage.py",
        "runtime": {"name": binary.name, "sha256": sha(binary)},
        "fixture_sources": {path: sha(root/path) for path in ("scripts/repository_corpus.py", "scripts/test_repository_coverage.py")},
        "environment": {"system": platform.system(), "machine": platform.machine(), "python": platform.python_version()},
        "measurement_notes": "Overview wall times include RPC/polling. RSS is a process sample after a cold overview, not peak memory. Published last_scan counters describe the published scan, not each warm request. Timings are observations, not a release performance pass.",
        "summary": {"tests": result.testsRun, "failures": len(result.failures), "errors": len(result.errors), "passed": result.wasSuccessful(), "repository_profiles": 14},
        "results": RepositoryCoverageTests.rows,
        "priority_assessment": {
            "status": "baseline_verified" if result.wasSuccessful() else "provisional_baseline_failed",
            "next_task": "Select and scope one subsequent adapter using the execution-guide review handoff",
            "implemented_adapter": "Literal local CommonJS file inputs (G10-D1), bounded local Go imports (G10-E2), and bounded Rust modules (G10-E3); separate resolver reviews are recorded in the execution guide",
            "next_adapter_candidate": "Select a currently unsupported form or language family after scoping its resolver contract",
            "basis": "Frontend, Node, mixed, Go and Rust profiles require located relationship evidence for their supported subsets. Their remaining gaps and inventory-only families are candidates; this is corpus evidence, not a measured public ecosystem popularity claim.",
            "candidates": [
                {"feature": "CommonJS directory/package/custom-loader forms", "profiles": ["frontend-web", "node-backend-library", "mixed-monorepo"], "reason": "Local file inputs are implemented; additional runtime/configuration semantics remain separately scoped."},
                {"feature": "Literal dynamic web imports", "profiles": ["node-backend-library"], "reason": "Existing web parser infrastructure; separate runtime-path and chunk/loading semantics from a located literal file reference."},
                {"feature": "Python namespaces", "profiles": ["python-backend-cli-library"], "reason": "Existing adapter but interpreter search-path and ambiguity rules need a separate conservative contract."},
                {"feature": "Additional Go/Rust forms and other language adapters", "profiles": ["go", "rust", "jvm-android", "dotnet", "native-c-cpp", "ruby-php"], "reason": "Bounded Go imports and Rust modules are implemented; remaining forms and new families need separate resolver/build-configuration contracts. Inventory fallback remains available."},
                {"feature": "SQL/notebook/infrastructure relationships", "profiles": ["data-analytics", "infrastructure-config"], "reason": "Requires new object/configuration/runtime semantics; one personal project's layout does not set priority."},
            ],
        },
        "unperformed": ["Native UI in this corpus runner", "Resolver review is recorded separately in the execution guide", "Release packaging/distribution", "Paid provider and real permission checks", "Network filesystems", "Peak RSS and release performance budgets", "Exhaustive build-system/dialect coverage"],
    }
    (directory/"coverage.json").write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n")
    lines = ["# Repository coverage baseline", "", "Synthetic fixtures only; passing inventory does not establish relationship support.", "",
             f"Assertions: {result.testsRun} tests, {len(result.failures)} failures, {len(result.errors)} errors. Overall result: {'passed' if result.wasSuccessful() else 'failed; priority assessment is provisional'}.", "",
             "| Profile | Capability tier | Result | Files | Verified references |", "| --- | --- | --- | --- | --- |"]
    by_test = {row["test"]: row for row in report["results"]}
    for p in corpus.profiles():
        row = by_test.get("test_profile_" + p.name.replace("-", "_"), {})
        observed = row.get("observed", {})
        lines.append(f"| {p.name} | {p.tier} | {row.get('status', 'not run')} | {observed.get('file_count', '—')} | {len(observed.get('relations', [])) if 'relations' in observed else '—'} |")
    lines += ["", "## Known gaps", ""]
    for p in corpus.profiles():
        lines.append(f"- **{p.name}:** " + " ".join(p.gaps))
    lines += ["", "## Additional variants", "", "| Variant | Result | Verified checks |", "| --- | --- | --- |"]
    for row in report["results"]:
        if not row["test"].startswith("test_profile_"):
            lines.append(f"| {row.get('profile', row['test'])} | {row['status']} | {'; '.join(row.get('checks', []))} |")
    lines += ["", "## Recommended order", "",
              "G10-H2 coverage reporting, G10-D1 exact CommonJS file inputs, G10-E2 bounded local Go imports, and G10-E3 bounded Rust modules are exercised by the shared profiles; required resolver reviews are recorded separately in the execution guide. Extension/package/custom-loader search, dynamic web imports, Python namespaces, additional Go/Rust forms, new language families and SQL/configuration/notebooks remain separate candidates. Select and scope one from the documented gaps; these fixtures do not establish public ecosystem popularity.", "",
              "## Measurements and limits", "", report["measurement_notes"], "",
              "This baseline tests one shape per profile plus explicit variants; existing focused adapter tests remain required. No universal semantic coverage or release readiness is claimed.", "",
              f"Runtime SHA-256: `{report['runtime']['sha256']}`. See coverage.json for located evidence, membership expectations, diagnostics, timings, assertions and failures.", ""]
    (directory/"coverage.md").write_text("\n".join(lines))
    print(f"Coverage reports: {directory}/coverage.json and coverage.md")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report-dir", type=Path, default=Path(__file__).resolve().parents[1]/"build/RepositoryCoverageEvidence")
    args = parser.parse_args()
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(RepositoryCoverageTests)
    result = unittest.TextTestRunner(verbosity=2, resultclass=CoverageResult).run(suite)
    write_reports(args.report_dir, result)
    sys.exit(0 if result.wasSuccessful() else 1)
