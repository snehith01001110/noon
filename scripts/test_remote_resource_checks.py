#!/usr/bin/env python3
"""Negative packaging oracles, using tiny private ELF fixtures (never executed)."""
import gzip
import hashlib
import json
from pathlib import Path
import shutil
import struct
import tempfile
import unittest
from check_remote_resources import elf_properties,inspect


def elf(machine):
    header=bytearray(120)
    header[:7]=b'\x7fELF\x02\x01\x01'
    struct.pack_into('<HHIQQQIHHHHHH',header,16,2,machine,1,0,64,0,0,64,56,1,64,0,0)
    struct.pack_into('<IIQQQQQQ',header,64,1,5,0,0,0,120,120,4096)
    return bytes(header)


class RemoteChecks(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory(prefix='noon-resource-check-');self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name);self.resources=self.root/'remote';self.resources.mkdir()
        self.installer=self.root/'source-install.sh';self.installer.write_text('#!/bin/sh\nexit 0\n')
        shutil.copyfile(self.installer,self.resources/'install.sh')
        self.manifest={'build':'0.3.0-4+fixture','files':{}}
        for arch,machine in [('x86_64',62),('aarch64',183)]:
            name=f'atlas-runtime-linux-{arch}.gz';packed=gzip.compress(elf(machine),mtime=0)
            (self.resources/name).write_bytes(packed)
            self.manifest['files'][name]={'size':len(packed),'sha256':hashlib.sha256(packed).hexdigest()}
        self.save()
    def save(self): (self.resources/'manifest.json').write_text(json.dumps(self.manifest))
    def test_valid_static_architectures_and_checksum(self):
        report=inspect(self.resources,self.installer)
        self.assertTrue(all(item['static'] and item['stripped'] for item in report['files'].values()))
    def test_tampered_payload_and_wrong_size_fail(self):
        name=next(iter(self.manifest['files']));path=self.resources/name
        original=path.read_bytes();path.write_bytes(original[:-1]+bytes([original[-1]^1]))
        with self.assertRaisesRegex(ValueError,'SHA-256'):inspect(self.resources,self.installer)
        path.write_bytes(original);self.manifest['files'][name]['size']+=1;self.save()
        with self.assertRaisesRegex(ValueError,'size'):inspect(self.resources,self.installer)
    def test_wrong_arch_dynamic_interpreter_and_symbols_fail(self):
        with self.assertRaisesRegex(ValueError,'machine'):elf_properties(elf(62),183)
        binary=bytearray(elf(62));struct.pack_into('<I',binary,64,3)
        with self.assertRaisesRegex(ValueError,'interpreter'):elf_properties(binary,62)
        binary=bytearray(elf(62));binary.extend(bytes(64));struct.pack_into('<Q',binary,40,120);struct.pack_into('<H',binary,60,1);struct.pack_into('<I',binary,124,2)
        with self.assertRaisesRegex(ValueError,'symbol table'):elf_properties(binary,62)
    def test_missing_payload_link_and_installer_drift_fail(self):
        path=self.resources/'atlas-runtime-linux-aarch64.gz';path.unlink()
        with self.assertRaisesRegex(ValueError,'inventory'):inspect(self.resources,self.installer)
        path.symlink_to(self.resources/'atlas-runtime-linux-x86_64.gz')
        with self.assertRaisesRegex(ValueError,'regular'):inspect(self.resources,self.installer)
        path.unlink();path.write_bytes(gzip.compress(elf(183),mtime=0))
        (self.resources/'install.sh').write_text('changed\n')
        with self.assertRaisesRegex(ValueError,'installer'):inspect(self.resources,self.installer)


if __name__=='__main__':unittest.main()
