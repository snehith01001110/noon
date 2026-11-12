#!/usr/bin/env python3
"""Validate the sealed Linux resources without executing ELF on macOS."""
import argparse
import gzip
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import tempfile

NAMES = {'x86_64':62, 'aarch64':183}
LIMIT = 12*1024*1024


def elf_properties(data, machine):
    if len(data)<64 or data[:6] != b'\x7fELF\x02\x01': raise ValueError('Expected ELF64 little-endian')
    if struct.unpack_from('<H',data,16)[0] not in (2,3): raise ValueError('ELF is not executable/static PIE')
    if struct.unpack_from('<H',data,18)[0] != machine: raise ValueError('Wrong ELF machine')
    phoff,shoff = struct.unpack_from('<QQ',data,32)
    phsize,phnum,shsize,shnum = struct.unpack_from('<HHHH',data,54)
    if phnum and (phsize<56 or phoff+phnum*phsize>len(data)): raise ValueError('Invalid program headers')
    if shnum and (shsize<64 or shoff+shnum*shsize>len(data)): raise ValueError('Invalid section headers')
    for i in range(phnum):
        at=phoff+i*phsize
        kind=struct.unpack_from('<I',data,at)[0]
        if kind==3: raise ValueError('ELF has a dynamic interpreter')
        if kind==2:
            start,size=struct.unpack_from('<Q',data,at+8)[0],struct.unpack_from('<Q',data,at+32)[0]
            if start+size>len(data) or size%16: raise ValueError('Invalid dynamic section')
            for entry in range(start,start+size,16):
                tag=struct.unpack_from('<q',data,entry)[0]
                if tag==1: raise ValueError('ELF depends on a shared library')
    for i in range(shnum):
        if struct.unpack_from('<I',data,shoff+i*shsize+4)[0]==2: raise ValueError('ELF retains its symbol table (not stripped)')
    return {'elf64_little_endian':True,'machine':machine,'static':True,'stripped':True}


def inspect(directory, installer):
    expected={'manifest.json','install.sh',*(f'atlas-runtime-linux-{a}.gz' for a in NAMES)}
    if directory.is_symlink() or not directory.is_dir(): raise ValueError('Remote resource directory is missing or linked')
    if {p.name for p in directory.iterdir()} != expected: raise ValueError('Remote resource inventory must contain exactly both payloads, installer and manifest')
    if any(p.is_symlink() or not p.is_file() for p in directory.iterdir()): raise ValueError('Remote resources must be regular files')
    manifest=json.loads((directory/'manifest.json').read_text())
    build=manifest.get('build')
    if not isinstance(build,str) or not 1<=len(build)<=128 or build.startswith('.') or not re.fullmatch('[A-Za-z0-9._+\\-]+',build): raise ValueError('Invalid helper build')
    if set(manifest.get('files',{})) != expected-{'manifest.json','install.sh'}: raise ValueError('Manifest must name exactly both helpers')
    if (directory/'install.sh').read_bytes() != installer.read_bytes(): raise ValueError('Bundled installer differs from frozen source')
    result={'build':build,'installer_matches':True,'files':{}}
    with tempfile.TemporaryDirectory(prefix='noon-elf-inspect-') as tmp:
        for arch,machine in NAMES.items():
            name=f'atlas-runtime-linux-{arch}.gz'; path=directory/name; metadata=manifest['files'][name]
            size=path.stat().st_size
            if not 1<=size<=LIMIT or type(metadata.get('size')) is not int or metadata['size']!=size: raise ValueError(f'{name}: size/budget mismatch')
            packed=path.read_bytes(); digest=hashlib.sha256(packed).hexdigest()
            if metadata.get('sha256') != digest: raise ValueError(f'{name}: SHA-256 mismatch')
            with gzip.open(path,'rb') as stream: data=stream.read(128*1024*1024+1)
            if len(data)>128*1024*1024: raise ValueError(f'{name}: unpacked helper too large')
            properties=elf_properties(data,machine)
            binary=Path(tmp)/arch; binary.write_bytes(data)
            description=subprocess.check_output(['file','-b',str(binary)],text=True).strip()
            result['files'][name]={'size':size,'sha256':digest,'unpacked_bytes':len(data),'file':description,**properties}
    return result


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('directory',type=Path)
    parser.add_argument('--installer',type=Path,default=Path(__file__).resolve().parent/'remote/install.sh')
    args=parser.parse_args()
    try: print(json.dumps(inspect(args.directory,args.installer),indent=2,sort_keys=True))
    except (OSError,ValueError,KeyError,TypeError) as error: parser.exit(1,f'Linux resource check failed: {error}\n')


if __name__=='__main__': main()
