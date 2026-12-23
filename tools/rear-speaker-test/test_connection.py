#!/usr/bin/env python3
"""How soon the laptop program notices a lost connection. Usage: test_connection.py PROGRAM
Plays the Apple TV: answers pings, then goes silent on one connection and closes the other."""
import json
import re
import socket
import struct
import subprocess
import sys
import threading
import time
import urllib.request

HELLO, WELCOME, PING, PONG = 1, 2, 3, 4


def frame(kind, body):
    return b"GRST" + bytes([1, kind, 0, 0]) + struct.pack("<I", len(body)) + body


class AppleTV:
    def __init__(self):
        self.server = socket.create_server(("127.0.0.1", 0))
        self.port = self.server.getsockname()[1]
        self.answering = True
        self.streams, self.clocks = [], []
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            s, _ = self.server.accept()
            threading.Thread(target=self.serve, args=(s,), daemon=True).start()

    def serve(self, s):
        try:
            while True:
                head = self.exactly(s, 12)
                body = self.exactly(s, struct.unpack("<I", head[8:])[0])
                if head[5] == HELLO:
                    (self.clocks if body[0] else self.streams).append(s)
                    s.sendall(frame(WELCOME, b"\0"))
                elif head[5] == PING and self.answering:
                    now = time.monotonic_ns()
                    s.sendall(frame(PONG, body + struct.pack("<QQ", now, now)))
        except OSError:
            pass

    @staticmethod
    def exactly(s, n):
        got = b""
        while len(got) < n:
            more = s.recv(n - len(got))
            if not more:
                raise OSError("closed")
            got += more
        return got


def main():
    program = subprocess.Popen([sys.argv[1], "--no-browser"], stdout=subprocess.PIPE, text=True)
    failures = 0
    try:
        for line in program.stdout:
            found = re.search(r"(http://127\S+?)/\?k=(\w+)", line)
            if found:
                break
        base, key = found.groups()

        def state():
            return json.load(urllib.request.urlopen(f"{base}/state?k={key}", timeout=5))

        def command(name, value=""):
            urllib.request.urlopen(urllib.request.Request(f"{base}/cmd?k={key}", f"{name}={value}".encode()), timeout=10).read()

        def until(connected, limit):
            start = time.monotonic()
            while time.monotonic() - start < limit:
                if state()["connected"] == connected:
                    return time.monotonic() - start
                time.sleep(0.01)
            return None

        def lose_stream(tv):
            tv.streams[-1].shutdown(socket.SHUT_RDWR)

        def lose_clock(tv):
            tv.clocks[-1].shutdown(socket.SHUT_RDWR)

        # The clock's reply never comes: waiting for it out used to take up to three seconds.
        for name, act, limit in (("sound connection closed, clock hanging", lose_stream, 0.3),
                                 ("clock connection closed", lose_clock, 0.8),
                                 ("Disconnect pressed, clock hanging", lambda tv: command("disconnect"), 0.3)):
            tv = AppleTV()
            command("connect", f"127.0.0.1:{tv.port}|123456")
            up = until(True, 5)
            time.sleep(1.5)
            tv.answering = False
            time.sleep(0.2)
            start = time.monotonic()
            act(tv)
            lost = until(False, 5)
            took = time.monotonic() - start
            ok = up is not None and lost is not None and took < limit
            failures += not ok
            print(f"  {'ok' if ok else 'FAIL'}  {name}: noticed after {took:.2f} s")
            command("disconnect")
    finally:
        program.kill()
    print(f"{failures} FAILED" if failures else "all passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
