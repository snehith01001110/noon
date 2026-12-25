#!/usr/bin/env python3
"""Private relay regressions: idle, byte/order preservation and pipelined delay;
ST1: a shaped connection's limit, its backpressure, and a stall."""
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
        self.clients = [self.client]
    def tearDown(self):
        for client in self.clients: client.close()
        self.proxy.close(); self.closed.set(); self.server.close(); self.thread.join(2)
        for connection in self.connections: connection.close()
    def received(self, count, client=None):
        client = client or self.client
        result = b''
        while len(result) < count:
            data = client.recv(count-len(result))
            self.assertTrue(data, 'Relay closed before all bytes arrived')
            result += data
        return result
    def shaped(self, rate=0):
        """A connection opened while the relay shapes: `rate` bytes a second each way."""
        self.proxy.shaped = True; self.proxy.rate = rate
        client = socket.socket()
        client.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 32768)
        client.connect(('127.0.0.1', self.proxy.port)); client.settimeout(10)
        self.clients.append(client)
        return client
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
    def test_shaped_stream_is_ordered_and_takes_the_limits_time(self):
        client = self.shaped(rate=200_000)
        data = bytes(range(256))*1600  # 400 kB: two seconds each way, the two overlapping
        start = time.monotonic()
        writer = threading.Thread(target=client.sendall, args=(data,)); writer.start()
        self.assertEqual(self.received(len(data), client), data); writer.join(2)
        elapsed = time.monotonic()-start
        self.assertGreater(elapsed, 1.7, 'The limit let more through than its rate')
        self.assertLess(elapsed, 3.0, 'The limit held back more than its rate')
        counters = self.proxy.counters()
        self.assertGreaterEqual(counters['up'], len(data)); self.assertGreaterEqual(counters['down'], len(data))
    def test_a_full_queue_stops_the_sender(self):
        # The echo server reads all it is given, so only the limit holds the sender back.
        # First the queue and the sockets' own buffers fill (about 0.5 MiB on this loopback);
        # after that the sender gets rid of what the link carries and no more.
        client = self.shaped(rate=100_000)
        client.setblocking(False)
        reader = threading.Thread(target=self.drain, args=(client,), daemon=True); reader.start()
        sent, block, start, filled = 0, bytes(8192), time.monotonic(), None
        while time.monotonic() < start+5:
            if filled is None and time.monotonic() >= start+1: filled = sent
            try: sent += client.send(block)
            except BlockingIOError: time.sleep(.002)
        self.assertGreater(filled, 50_000, 'Nothing passed the limit')
        self.assertLess(filled, 1_500_000, 'The sender never felt the limit')
        # Four seconds of a 100 kB/s link, and one window's worth the receiver opens at a time.
        self.assertLess(sent-filled, 800_000, 'A stopped sender got more through than the link carries')
        self.assertGreater(sent-filled, 150_000, 'A stopped sender never started again')
    def drain(self, client):
        while not self.proxy.closed.is_set():
            try:
                if not client.recv(65536): return
            except BlockingIOError: time.sleep(.005)
            except OSError: return
    def test_shaped_delay_and_limit_change_on_an_open_connection(self):
        client = self.shaped()
        start = time.monotonic()
        client.sendall(b'a'); self.assertEqual(self.received(1, client), b'a')
        self.assertGreater(time.monotonic()-start, .035, 'A round trip took less than its two delays')
        self.proxy.delay = .1
        start = time.monotonic()
        client.sendall(b'b'); self.assertEqual(self.received(1, client), b'b')
        self.assertGreater(time.monotonic()-start, .19, 'The open connection kept its old delay')
        self.proxy.delay = .02; self.proxy.rate = 50_000
        data = bytes(100_000)
        start = time.monotonic()
        writer = threading.Thread(target=client.sendall, args=(data,)); writer.start()
        self.assertEqual(self.received(len(data), client), data); writer.join(2)
        self.assertGreater(time.monotonic()-start, 1.6, 'The open connection took no limit')
    def test_stall_holds_everything_then_delivers_it_in_order(self):
        for client in [self.client, self.shaped()]:
            client.sendall(b'before'); self.assertEqual(self.received(6, client), b'before')
            start = time.monotonic()
            self.proxy.stall(300)
            self.assertLess(time.monotonic()-start, .05, 'stall() waited')
            for piece in [b'one ', b'two ', b'three']:
                client.sendall(piece); time.sleep(.03)
            client.settimeout(.12)
            with self.assertRaises(socket.timeout): client.recv(64)
            client.settimeout(5)
            self.assertEqual(self.received(13, client), b'one two three')
            elapsed = time.monotonic()-start
            self.assertGreater(elapsed, .29, 'Bytes passed during the stall')
            self.assertLess(elapsed, .6, 'The stall outlasted its time')


if __name__ == '__main__': unittest.main()
