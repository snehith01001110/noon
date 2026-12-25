#!/usr/bin/env python3
"""Bounded TCP relay for private SSH fixtures whose kernel has no netem.

Pause forwarding in both directions without discarding/reordering SSH bytes.
Only ephemeral localhost listeners and their own connections are ever closed.

ST1: a connection opened while `shaped` is set also has a bandwidth limit
each way (`rate`, bytes a second; 0 is none): a token bucket behind a queue
of `QUEUE` bytes. A full queue stops reading, so the sender's own TCP window
closes and it feels the limit, as behind a slow link. `delay` and `rate` may
change while such a connection is open. `stall(ms)` holds every connection's
delivery, then lets what arrived meanwhile through at once: a loss
recovery's shape. `counters()` is the bytes delivered each way.

It ends TCP on both sides, so it models a link's delay, limit and stalls but
not TCP's own behaviour over one (slow start, loss). Ahead of the queue the
Mac's loopback sockets hold about another 0.5 MiB whatever buffer size they
are asked for (measured, macOS 27), so a sender is stopped later than a
real slow path would stop it. Bytes still arrive in the order sent, so one
stream's timing doesn't depend on where its bytes waited.
"""
import collections
import queue
import socket
import threading
import time


class SSHNetworkProxy:
    # A shaped direction's queue ahead of its limit.
    QUEUE = 65536
    # What a shaped direction may hold on its way (delayed or stalled).
    IN_FLIGHT = 1 << 20

    def __init__(self, target_port, delay_ms=0):
        self.target_port = target_port
        self.delay = delay_ms / 1000
        self.shaped = False
        self.rate = 0
        self.stalled_until = 0.0
        self.delivered = {'up': 0, 'down': 0}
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
            shaped = self.shaped
            outgoing = None
            try:
                outgoing = socket.create_connection(('127.0.0.1', self.target_port), 2)
                outgoing.settimeout(None)
                incoming.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                outgoing.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
            except OSError:
                incoming.close()
                if outgoing: outgoing.close()
                continue
            with self.lock: self.sockets.update([incoming, outgoing])
            for source, target, way in [(incoming, outgoing, 'up'), (outgoing, incoming, 'down')]:
                copy = self._shaped_copy if shaped else self._delayed_copy if self.delay else self._copy
                thread = threading.Thread(target=copy, args=(source, target, way), daemon=True)
                self.threads.append(thread)
                thread.start()

    def _may_send(self):
        """Waits out a pause or a stall; False once closed."""
        while not self.closed.is_set():
            if not self.forward.wait(.1): continue
            remaining = self.stalled_until - time.monotonic()
            if remaining <= 0: return True
            self.closed.wait(min(remaining, .1))
        return False

    def _send(self, target, data, way):
        target.sendall(data)
        with self.lock: self.delivered[way] += len(data)

    def _copy(self, source, target, way):
        try:
            while not self.closed.is_set():
                data = source.recv(65536)
                if not data: break
                if not self._may_send(): return
                self._send(target, data, way)
        except OSError: pass
        finally:
            # Closing both halves unblocks the sibling forwarding thread.
            for connection in [source, target]:
                try: connection.shutdown(socket.SHUT_RDWR)
                except OSError: pass
                connection.close()
                with self.lock: self.sockets.discard(connection)

    def _delayed_copy(self, source, target, way):
        # Delay a stream without charging every chunk another RTT. A bounded
        # pipeline retains timestamps/order and allows adjacent chunks to flow.
        pending = queue.Queue(maxsize=16)  # at most 1 MiB per direction
        ended = threading.Event()
        def send():
            try:
                while not self.closed.is_set():
                    try: item = pending.get(timeout=.1)
                    except queue.Empty:
                        if ended.is_set(): return
                        continue
                    if item is None: return
                    ready, data = item
                    if self.closed.wait(max(0, ready - time.monotonic())): return
                    if not self._may_send(): return
                    self._send(target, data, way)
            except OSError: pass
            finally:
                ended.set()
                try: source.shutdown(socket.SHUT_RD)
                except OSError: pass
        writer = threading.Thread(target=send, daemon=True)
        writer.start()
        try:
            while not self.closed.is_set() and not ended.is_set():
                data = source.recv(65536)
                item = (time.monotonic() + self.delay, data) if data else None
                while not self.closed.is_set() and not ended.is_set():
                    try: pending.put(item, timeout=.1); break
                    except queue.Full: pass
                if not data: break
            writer.join()
        except OSError: pass
        finally:
            ended.set()
            for connection in [source, target]:
                try: connection.shutdown(socket.SHUT_RDWR)
                except OSError: pass
                connection.close()
                with self.lock: self.sockets.discard(connection)

    def _shaped_copy(self, source, target, way):
        """One direction of a shaped connection, three stages each on its own
        thread: read into the queue (never past QUEUE bytes), leave it at
        `rate` with the time each slice is due after `delay`, and deliver
        slices when due unless paused or stalled."""
        waiting = collections.deque()  # bytes read, ahead of the limit
        flying = collections.deque()   # (due, bytes) past the limit
        sizes = {'waiting': 0, 'flying': 0}
        change = threading.Condition()
        ended = threading.Event()
        def done(): return ended.is_set() or self.closed.is_set()

        def limit():
            tokens, last = 0.0, time.monotonic()
            # `ended` here: delivery failed (the other side closed). The end of the
            # stream itself arrives as None, after everything read before it.
            while not ended.is_set():
                with change:
                    while not waiting and not done(): change.wait(.1)
                    if not waiting: break
                    data = waiting[0]
                if data is None: break
                rate = self.rate
                # A slice is at most 5 ms of the link, and never under one segment.
                size = len(data) if rate <= 0 else min(len(data), max(1448, int(rate * .005)))
                if rate > 0:
                    now = time.monotonic()
                    # The bucket holds 20 ms of the link: a sleep that overran loses nothing.
                    tokens = min(max(size, rate * .02), tokens + (now - last) * rate)
                    last = now
                    if tokens < size:
                        if self.closed.wait(min(.1, (size - tokens) / rate)): break
                        continue
                    tokens -= size
                else: tokens, last = 0.0, time.monotonic()
                with change:
                    while sizes['flying'] >= self.IN_FLIGHT and not done(): change.wait(.1)
                    if done() and sizes['flying'] >= self.IN_FLIGHT: break
                    if size == len(data): waiting.popleft()
                    else: waiting[0] = data[size:]
                    sizes['waiting'] -= size; sizes['flying'] += size
                    flying.append((time.monotonic() + self.delay, data[:size]))
                    change.notify_all()
            with change:
                flying.append(None); change.notify_all()

        def deliver():
            try:
                while True:
                    with change:
                        while not flying and not self.closed.is_set(): change.wait(.1)
                        if not flying: return
                        item = flying[0]
                    if item is None: return
                    due, data = item
                    if self.closed.wait(max(0, due - time.monotonic())): return
                    if not self._may_send(): return
                    self._send(target, data, way)
                    with change:
                        flying.popleft(); sizes['flying'] -= len(data); change.notify_all()
            except OSError: pass
            finally:
                ended.set()
                with change: change.notify_all()
                try: source.shutdown(socket.SHUT_RD)
                except OSError: pass

        threads = [threading.Thread(target=limit, daemon=True), threading.Thread(target=deliver, daemon=True)]
        for thread in threads: thread.start()
        try:
            while not done():
                with change:
                    # A full queue: nothing is read, and the sender's window closes.
                    while sizes['waiting'] >= self.QUEUE and not done(): change.wait(.1)
                    room = self.QUEUE - sizes['waiting']
                if done(): break
                data = source.recv(min(16384, room))
                with change:
                    waiting.append(data or None); sizes['waiting'] += len(data); change.notify_all()
                if not data: break
            for thread in threads: thread.join()
        except OSError: pass
        finally:
            ended.set()
            with change: change.notify_all()
            for connection in [source, target]:
                try: connection.shutdown(socket.SHUT_RDWR)
                except OSError: pass
                connection.close()
                with self.lock: self.sockets.discard(connection)

    def pause(self, seconds):
        self.forward.clear()
        try: time.sleep(seconds)
        finally: self.forward.set()

    def stall(self, ms):
        """Nothing is delivered for `ms`, then what arrived meanwhile at once. Returns at once."""
        self.stalled_until = max(self.stalled_until, time.monotonic() + ms / 1000)

    def counters(self):
        """Bytes delivered so far: `up` from the connecting side, `down` to it."""
        with self.lock: return dict(self.delivered)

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
