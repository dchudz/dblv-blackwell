#!/usr/bin/env python3
"""A UDP relay for the live-rounds test that loses chosen messages once.

Usage:   udp_drop.py LISTEN_PORT RUNNER_PORT [ready:K] [nonce:K] [answer:K] ...

The Sentry talks to LISTEN_PORT, and the runner listens on RUNNER_PORT, both
on this machine. Every datagram is passed on, except the first READY, nonce
or answer of each round named. Ends at the runner's BYE, or after 20 seconds
of silence.
"""
import select
import socket
import struct
import sys

TYPES = {"ready": 2, "nonce": 3, "answer": 4}   # live_proto.h
BYE = 5


def main():
    listen, runner = int(sys.argv[1]), int(sys.argv[2])
    lose = set()
    for word in sys.argv[3:]:
        kind, _, seq = word.partition(":")
        lose.add((TYPES[kind], int(seq)))
    front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    front.bind(("127.0.0.1", listen))
    back = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    back.connect(("127.0.0.1", runner))
    sentry = None
    lost = []
    while True:
        readable, _, _ = select.select([front, back], [], [], 20)
        if not readable:
            print("udp_drop: lost once:", sorted(lost), "(ended on silence)")
            return 0
        for sock in readable:
            if sock is front:
                data, sentry = front.recvfrom(2048)
            else:
                data = back.recv(2048)
            kind, seq = struct.unpack_from("<II", data, 4) if len(data) >= 12 else (0, 0)
            if (kind, seq) in lose:
                lose.discard((kind, seq))
                lost.append((kind, seq))
                continue
            if sock is front:
                back.send(data)
            elif sentry:
                front.sendto(data, sentry)
            if sock is back and kind == BYE:
                print("udp_drop: lost once:", sorted(lost))
                return 0


if __name__ == "__main__":
    sys.exit(main())
