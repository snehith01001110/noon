#!/usr/bin/env python3
"""Optional G10-C compiler acceptance: compile only these disposable, agent-owned sources."""
import json
import os
from pathlib import Path
import subprocess
import unittest
import test_runtime
import test_graph_index

ROOT=Path(__file__).resolve().parents[1]
EXPORTER=ROOT/'Tools/SwiftCompilerEvidence/.build/debug/atlas-swift-evidence'
TOOLCHAIN=Path(subprocess.check_output(['/usr/bin/xcrun','--find','swiftc'],text=True).strip()).parents[1]
LIBRARY=TOOLCHAIN/'lib/libIndexStore.dylib'

class CompilerEvidenceTests(unittest.TestCase):
    setUp=test_runtime.RuntimeTests.setUp
    tearDown=test_runtime.RuntimeTests.tearDown
    git=test_runtime.RuntimeTests.git
    graph=test_graph_index.GraphIndexTests.graph
    ready=test_graph_index.GraphIndexTests.ready

    def compile(self):
        folder=self.repo/'Sources/App'; folder.mkdir(parents=True)
        (folder/'Store.swift').write_text('struct Store {}\n')
        (folder/'View.swift').write_text('func makeStore() -> Store { Store() }\n')
        self.git('add','.'); self.git('commit','-qm','compiler fixture')
        self.index=self.root/'compiler-index'
        subprocess.run(['/usr/bin/xcrun','swiftc','-emit-library','-module-name','Fixture',str(folder/'Store.swift'),str(folder/'View.swift'),'-index-store-path',str(self.index),'-o',str(self.root/'fixture.dylib')],check=True,capture_output=True,timeout=60)

    def export(self):
        return subprocess.run([str(EXPORTER),str(self.repo),str(self.index),str(LIBRARY)],capture_output=True,text=True,timeout=30)

    def test_real_indexstoredb_occurrences_attach_and_become_stale_after_edit(self):
        self.compile(); result=self.export(); self.assertEqual(result.returncode,0,result.stderr)
        snapshot=json.loads(result.stdout); self.assertGreater(len(snapshot['references']),0)
        self.assertTrue(all(r['symbol_usr'].startswith('s:') for r in snapshot['references']))
        config=self.client.call('project.graph.configuration',{'id':self.project})
        self.client.call('project.graph.configure',dict(id=self.project,expected_revision=config['revision'],edit=dict(op='swift_semantic',snapshot=snapshot)))
        current=self.ready(); self.assertGreater(len(current['edges']),0); self.assertTrue(all(e['kind']=='swift_compiler_reference' for e in current['edges']))
        source=self.repo/'Sources/App/View.swift'; stamp=source.stat(); source.write_text('func makeStore() -> Store { return Store() }\n'); os.utime(source,ns=(stamp.st_atime_ns,stamp.st_mtime_ns))
        stale=self.ready(current['revision']); self.assertEqual(stale['edges'],[]); self.assertIn('swift_semantic_stale',{d['code'] for d in stale['diagnostics']})
        exported=self.export(); self.assertNotEqual(exported.returncode,0); self.assertIn('stale',exported.stderr.lower())

    def test_absent_store_and_source_symlinks_are_unavailable(self):
        self.compile(); self.index=self.root/'absent-index'; missing=self.export(); self.assertNotEqual(missing.returncode,0)
        (self.repo/'Sources/App/Store.swift').unlink(); (self.repo/'Sources/App/Store.swift').symlink_to(self.root/'secret.swift')
        outside=self.root/'secret.swift'; outside.write_text('struct Store {}')
        symlink=self.export(); self.assertNotEqual(symlink.returncode,0); self.assertIn('symlink',symlink.stderr.lower())

if __name__=='__main__': unittest.main(verbosity=2)
