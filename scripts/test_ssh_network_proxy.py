#!/usr/bin/env python3
"""Private relay regressions: idle, byte/order preservation and pipelined delay."""
import socket
import threading
import time
import unittest
from ssh_network_proxy import SSHNetworkProxy


class ProxyTests(unittest.TestCase):
    def setUp(self):
        self.server = socket.socket()
        self.server.bind(('127.0.0.1', 0)); self.server.listen(8); self.server.settimeout(.1)
        self.closed = threading.Event(); self.connections = []
        def accept():
            while not self.closed.is_set():
                try: connection, _ = self.server.accept()
                except socket.timeout: continue
                except OSError: return
                self.connections.append(connection)
                def echo(connection=connection):
                    try:
                        while data := connection.recv(65536): connection.sendall(data)
                    except OSError: pass
                threading.Thread(target=echo, daemon=True).start()
        self.thread = threading.Thread(target=accept, daemon=True); self.thread.start()
        self.proxy = SSHNetworkProxy(self.server.getsockname()[1], 20)
        self.client = socket.create_connection(('127.0.0.1', self.proxy.port)); self.client.settimeout(5)
    def tearDown(self):
        self.client.close(); self.proxy.close(); self.closed.set(); self.server.close(); self.thread.join(2)
        for connection in self.connections: connection.close()
    def received(self, count):
        result = b''
        while len(result) < count:
            data = self.client.recv(count-len(result))
            self.assertTrue(data, 'Relay closed before all bytes arrived')
            result += data
        return result
    def test_idle_link_survives_the_connect_timeout(self):
        self.client.sendall(b'initial'); self.assertEqual(self.received(7), b'initial')
        time.sleep(2.2)
        self.client.sendall(b'after idle'); self.assertEqual(self.received(10), b'after idle')
    def test_large_stream_is_ordered_and_delay_is_pipelined(self):
        data = bytes(range(256))*4096
        start = time.monotonic()
        writer = threading.Thread(target=self.client.sendall, args=(data,)); writer.start()
        self.assertEqual(self.received(len(data)), data); writer.join(2)
        self.assertLess(time.monotonic()-start, .8, 'Every chunk incurred another link delay')
    def test_pause_retains_bytes_until_forwarding_resumes(self):
        self.proxy.forward.clear()
        self.client.sendall(b'paused')
        self.client.settimeout(.1)
        with self.assertRaises(socket.timeout): self.client.recv(6)
        self.proxy.forward.set(); self.client.settimeout(5)
        self.assertEqual(self.received(6), b'paused')


if __name__ == '__main__': unittest.main()
