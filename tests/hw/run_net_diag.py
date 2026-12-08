#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Run net_diag.s on an Ultimate and print its command interface trace.

    python run_net_diag.py <host> [--board elite|c64u] [--tcp 6464]

The same echo servers, build and boards as run_net_probe.py; the program
sends a fixed list of network commands (identify, open TCP, two empty
READs, identify, the "!", a WRITE and its echo, close) and logs the control
register through each handshake. notes/arena.md, 1.1.1.
"""
import argparse
import socket
import subprocess
import sys
import threading
import time

import run_net_probe as P

EVENTS = {1: "before bytes", 2: "after bytes", 3: "after PUSH", 4: "changed", 5: "ERROR bit",
          6: "after CLRERR", 7: "after reply", 8: "after status", 9: "after DACC", 10: "DACC taken"}
NAMES = ["IDENTIFY", "OPEN_TCP", "READ (empty)", "READ (empty)", "IDENTIFY", "READ (the !)",
         "WRITE AB", "READ (AB back)", "CLOSE"]


def ctrl(v):
    state = {0: "idle", 0x10: "busy", 0x20: "last", 0x30: "more"}[v & 0x30]
    flags = [f for b, f in ((0x80, "DATA"), (0x40, "STAT"), (0x08, "ERR"), (0x02, "DACC"), (0x01, "BUSY"))
             if v & b]
    return f"${v:02X} {state:4} {' '.join(flags)}"


def silent_server(port):
    """Accepts, echoes, never speaks first."""
    ls = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    ls.bind(("0.0.0.0", port))
    ls.listen(4)
    while True:
        c, addr = ls.accept()
        P.note(f"tcp connect from {addr[0]}:{addr[1]} (silent)")

        def echo(c=c):
            while True:
                d = c.recv(4096)
                if not d:
                    P.note("tcp closed")
                    return
                P.note(f"tcp echo {d!r}")
                c.sendall(d)
        threading.Thread(target=echo, daemon=True).start()


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("host")
    ap.add_argument("--board", choices=("elite", "c64u"), default="elite")
    ap.add_argument("--tcp", type=int, default=6464)
    ap.add_argument("--trx", default=r"D:\Repos\TRX64-Ultimate-vicx")
    ap.add_argument("--dir", default="/SD/vicx-tests/net")
    ap.add_argument("--silent", action="store_true",
                    help="the TCP server sends no \"!\", only echoes: nothing arrives before the WRITE")
    ap.add_argument("--quiet-for", type=float, default=3,
                    help="seconds after the start before the first memory read over REST")
    ap.add_argument("--start-wait", type=int, default=0, help="frames the program waits before its first command")
    a = ap.parse_args()

    ip = P.local_ip_towards(a.host)
    threading.Thread(target=silent_server if a.silent else P.tcp_server, args=(a.tcp,), daemon=True).start()
    P.BUILD.mkdir(exist_ok=True)
    (P.BUILD / "net_cfg.inc").write_text(f'.define NET_HOST "{ip}"\nTCP_PORT = {a.tcp}\nUDP_PORT = 0\n'
                                         + (f"START_WAIT = {a.start_wait}\n" if a.start_wait else ""))
    obj, prg = P.BUILD / "net_diag.o", P.BUILD / "net_probe.prg"     # the C64U path uploads net_probe.prg
    subprocess.run([P.CC65 / "ca65", "-I", P.BUILD, "-o", obj, P.HERE / "net_diag.s"], check=True)
    subprocess.run([P.CC65 / "ld65", "-C", P.REPO / "demos" / "lib" / "demo.cfg", "-o", prg, obj], check=True)

    board = P.Elite(a.host) if a.board == "elite" else P.C64U(a.host, a.trx, a.dir)
    board.run(prg)
    time.sleep(a.quiet_for)
    for _ in range(30):
        time.sleep(1)
        try:
            if board.readmem(0xC001, 1)[0] == 0xAA:
                break
        except OSError:
            pass
    else:
        print("did not finish; partial results")
    res = board.readmem(0xC000, 0x100)
    n = res[2] | res[3] << 8
    trace = b""
    for o in range(0, n, 256):
        trace += board.readmem(0xC100 + o, min(256, n - o))
    recs = b""
    for o in range(0, 9 * 0x40, 256):
        recs += board.readmem(0xC800 + o, min(256, 9 * 0x40 - o))
    print(f"ID ${res[0]:02X}, trace {n // 2} events")
    for i in range(0, n, 2):
        e, v = trace[i], trace[i + 1]
        if e & 0x80:
            k = e & 0x7F
            r = recs[k * 0x40:(k + 1) * 0x40]
            status = r[0x20:].split(b"\0")[0].decode("latin-1")
            print(f"-- {k} {NAMES[k] if k < len(NAMES) else '?'}: reply ({r[0]}) {r[1:1 + min(r[0], 31)].hex(' ')}"
                  f"  status {status!r}")
        print(f"   {EVENTS.get(e & 0x7F, 'start') if not e & 0x80 else 'start':13} {ctrl(v)}")
    print("server log:")
    for t, text in P.log:
        print(f"    {t:5.2f} s  {text}")


if __name__ == "__main__":
    sys.exit(main())
