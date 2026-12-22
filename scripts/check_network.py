#!/usr/bin/env python3
"""PL23: Noon opens a network connection only to send what the user chose to send, or to
notify an iPhone that asked for it (PN1).

Fails when a Swift or Rust source outside the allowed files uses a network API
(URLSession, URLRequest, NWConnection, the Network framework, sockets to a host, an
HTTP client crate). Allowed: Core's Feedback.swift (the post a user's Send makes) and
PhonePushService.swift (a paired iPhone's notifications, encrypted for it).
NetworkPath.swift may import the Network framework, to ask macOS whether there is a
network (NWPathMonitor, PH21): it connects to nothing, so every other rule holds there.
Updates are Sparkle's own (a framework, not these sources); SSH is the user's `ssh`
command; the runtime's sockets are Unix-domain only."""
import pathlib, re, sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ALLOWED = {'Core/Sources/AtlasCore/Feedback.swift', 'Core/Sources/AtlasCore/PhonePushService.swift'}
ONLY_WATCHES = 'Core/Sources/AtlasCore/NetworkPath.swift'
IMPORT = re.compile(r'^\s*import\s+Network\s*$')
SWIFT = re.compile(r'\b(URLSession|URLRequest|NWConnection|NWListener|NWEndpoint|NSURLConnection|CFStreamCreatePairWithSocketToHost|SCNetworkReachability)\b|^\s*import\s+Network\b', re.M)
RUST = re.compile(r'\b(TcpStream|TcpListener|UdpSocket|reqwest|ureq|hyper|isahc|curl::)\b')
hits = []
for path in sorted(list(ROOT.glob('Atlas/**/*.swift')) + list(ROOT.glob('Core/Sources/**/*.swift')) + list(ROOT.glob('Terminal/Sources/**/*.swift'))):
    relative = str(path.relative_to(ROOT))
    if relative in ALLOWED:
        continue
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if relative == ONLY_WATCHES and IMPORT.match(line):
            continue
        if not line.strip().startswith('//') and SWIFT.search(line):
            hits.append(f'{relative}:{number}: {line.strip()[:100]}')
for path in sorted(ROOT.glob('Runtime/src/**/*.rs')):
    for number, line in enumerate(path.read_text().splitlines(), 1):
        if not line.strip().startswith('//') and RUST.search(line):
            hits.append(f'{path.relative_to(ROOT)}:{number}: {line.strip()[:100]}')
if hits:
    print("A network connection outside what the user sends (PL23):")
    print('\n'.join(hits))
    sys.exit(1)
print('check_network: only Feedback.swift and PhonePushService.swift open a connection')
