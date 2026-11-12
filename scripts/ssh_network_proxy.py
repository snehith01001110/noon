#!/usr/bin/env python3
"""Bounded TCP relay for private SSH fixtures whose kernel has no netem.

Pause forwarding in both directions without discarding/reordering SSH bytes.
Only ephemeral localhost listeners and their own connections are ever closed.
"""
import socket
import threading
import time


class SSHNetworkProxy:
    def __init__(self, target_port):
        self.target_port = target_port
        self.listener = socket.socket()
        self.listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.listener.bind(('127.0.0.1', 0))
        self.port = self.listener.getsockname()[1]
        self.listener.listen(32)
        self.listener.settimeout(.2)
        self.forward = threading.Event()
        self.forward.set()
        self.closed = threading.Event()
        self.lock = threading.Lock()
        self.sockets = set()
        self.threads = []
        self.thread = threading.Thread(target=self._accept, daemon=True)
        self.thread.start()

    def _accept(self):
        while not self.closed.is_set():
            try: incoming, _ = self.listener.accept()
            except socket.timeout: continue
            except OSError: break
            try:
                outgoing = socket.create_connection(('127.0.0.1', self.target_port), 2)
            except OSError:
                incoming.close()
                continue
            with self.lock: self.sockets.update([incoming, outgoing])
            for source, target in [(incoming, outgoing), (outgoing, incoming)]:
                thread = threading.Thread(target=self._copy, args=(source, target), daemon=True)
                self.threads.append(thread)
                thread.start()

    def _copy(self, source, target):
        try:
            while not self.closed.is_set():
                data = source.recv(65536)
                if not data: break
                while not self.forward.wait(.1):
                    if self.closed.is_set(): return
                target.sendall(data)
        except OSError: pass
        finally:
            # Closing both halves unblocks the sibling forwarding thread.
            for connection in [source, target]:
                try: connection.shutdown(socket.SHUT_RDWR)
                except OSError: pass
                connection.close()
                with self.lock: self.sockets.discard(connection)

    def pause(self, seconds):
        self.forward.clear()
        try: time.sleep(seconds)
        finally: self.forward.set()

    def close(self):
        self.closed.set()
        self.forward.set()
        self.listener.close()
        self.thread.join(2)
        with self.lock: connections = list(self.sockets)
        for connection in connections:
            try: connection.shutdown(socket.SHUT_RDWR)
            except OSError: pass
            connection.close()
        for thread in self.threads: thread.join(2)
