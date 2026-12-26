#!/usr/bin/env python3
"""A UDP relay for the live-rounds test that loses chosen messages once.

Usage:   udp_drop.py LISTEN_PORT RUNNER_PORT [hello] [ready:K] [nonce:K] [answer:K] ...

The Sentry talks to LISTEN_PORT, and the runner listens on RUNNER_PORT, both
on this machine. Every datagram is passed on, except the first READY, nonce
or answer of each round named and, with "hello", the runner's answer to the
Sentry's HELLO. Prints "listening" when its port is open, and at the end
what it lost. Ends at the runner's BYE, or after 20 seconds of silence.
"""
import select
import socket
import struct
import sys

FROM_RUNNER = {"hello": 1, "ready": 2, "answer": 4}     # the message types of live_proto.h
FROM_SENTRY = {"nonce": 3}
BYE = 5


def main():
    listen, runner = int(sys.argv[1]), int(sys.argv[2])
    lose = {}
    for word in sys.argv[3:]:
        kind, _, seq = word.partition(":")
        from_runner = kind in FROM_RUNNER
        lose[(from_runner, (FROM_RUNNER if from_runner else FROM_SENTRY)[kind], int(seq or 0))] = word
    front = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    front.bind(("127.0.0.1", listen))
    back = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    back.connect(("127.0.0.1", runner))
    print("udp_drop: listening", flush=True)
    sentry = None
    lost = []
    while True:
        readable, _, _ = select.select([front, back], [], [], 20)
        if not readable:
            print("udp_drop: lost", " ".join(sorted(lost)), "(ended on silence)")
            return 0
        for sock in readable:
            try:
                if sock is front:
                    data, sentry = front.recvfrom(2048)
                else:
                    data = back.recv(2048)
            except OSError:
                continue        # the runner's port is not open yet
            kind, seq = struct.unpack_from("<II", data, 4) if len(data) >= 12 else (0, 0)
            word = lose.pop((sock is back, kind, seq), None)
            if word:
                lost.append(word)
                continue
            if sock is front:
                back.send(data)
            elif sentry:
                front.sendto(data, sentry)
            if sock is back and kind == BYE:
                print("udp_drop: lost", " ".join(sorted(lost)))
                return 0


if __name__ == "__main__":
    sys.exit(main())
