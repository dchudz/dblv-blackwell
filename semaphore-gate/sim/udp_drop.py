#!/usr/bin/env python3
"""A UDP relay for the live-rounds test that loses chosen messages.

Usage:   udp_drop.py LISTEN_PORT RUNNER_PORT [hello] [ready:K] [nonce:K] [answer:K] ...

The Sentry talks to LISTEN_PORT, and the runner listens on RUNNER_PORT, both
on this machine. Every datagram is passed on, except the first READY, nonce
or answer of each round named and, with "hello", the runner's answer to the
Sentry's HELLO. A word given twice loses the first two. It also checks that
a message sent again is the same bytes as the first time. Prints "listening"
when its port is open, and at the end what it lost and what it saw change.
Ends at the runner's BYE, or after 20 seconds of silence.
"""
import collections
import select
import socket
import struct
import sys

FROM_RUNNER = {"hello": 1, "ready": 2, "answer": 4}     # the message types of live_proto.h
FROM_SENTRY = {"nonce": 3}
BYE = 5


def report(lost, changed, how=""):
    print("udp_drop: lost", " ".join(sorted(lost)) + how)
    print("udp_drop: sent again with other bytes:", " ".join(changed) if changed else "none")
    return 1 if changed else 0


def main():
    listen, runner = int(sys.argv[1]), int(sys.argv[2])
    lose = collections.Counter()
    words = {}
    for word in sys.argv[3:]:
        kind, _, seq = word.partition(":")
        from_runner = kind in FROM_RUNNER
        key = (from_runner, (FROM_RUNNER if from_runner else FROM_SENTRY)[kind], int(seq or 0))
        lose[key] += 1
        words[key] = word
    front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    front.bind(("127.0.0.1", listen))
    back = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    back.connect(("127.0.0.1", runner))
    print("udp_drop: listening", flush=True)
    sentry = None
    lost, changed, first = [], [], {}
    while True:
        readable, _, _ = select.select([front, back], [], [], 20)
        if not readable:
            return report(lost, changed, " (ended on silence)") or 1
        for sock in readable:
            try:
                if sock is front:
                    data, sentry = front.recvfrom(2048)
                else:
                    data = back.recv(2048)
            except OSError:
                continue        # the runner's port is not open yet
            kind, seq = struct.unpack_from("<II", data, 4) if len(data) >= 12 else (0, 0)
            key = (sock is back, kind, seq)
            if first.setdefault(key, data) != data:
                changed.append("%s:%d:%d" % ("runner" if sock is back else "sentry", kind, seq))
            if lose[key] > 0:
                lose[key] -= 1
                lost.append(words[key])
                continue
            try:
                if sock is front:
                    back.send(data)
                elif sentry:
                    front.sendto(data, sentry)
            except OSError:
                pass            # nobody is listening there just now
            if sock is back and kind == BYE:
                return report(lost, changed)


if __name__ == "__main__":
    sys.exit(main())
