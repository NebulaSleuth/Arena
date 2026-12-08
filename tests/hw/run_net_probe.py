#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Run net_probe.s on an Ultimate and report what its network target does.

    python run_net_probe.py <host> [--board elite|c64u] [--tcp 6464] [--udp 6465]

Starts an echo server on this PC (TCP: one "!" a second after a connection
opens, then an echo of everything; UDP: every datagram back to its sender),
builds the probe with this PC's address as seen from <host>, runs it on the
Ultimate and reads its results from $C000.

--board elite (default): the Ultimate firmware's REST API, no password; the
PRG is sent with run_prg. --board c64u: the TRX64 core on the C64 Ultimate,
through tools/c64u.py of the TRX64-VIC-X repository (C64U_HOST and its token
file; --trx names that checkout); the PRG goes by FTP to --dir and is
started from there. Both reset the machine. Milestone M0 of notes/arena.md.
"""
import argparse
import base64
import ftplib
import io
import json
import os
import socket
import statistics
import subprocess
import sys
import threading
import time
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
CC65 = Path(os.environ.get("VICX_CC65", r"D:\Repos\TimeWarrior\tools\cc65\bin"))
BUILD = HERE / "build"
PAL_HZ, NTSC_HZ = 985248, 1022727
STEPS = {2: "IDENTIFY", 3: "GET_INTERFACE_COUNT", 4: "GET_IPADDR", 5: "OPEN_TCP",
         6: "READ (nothing there)", 7: "READ until '!'", 8: "TCP round trips",
         9: "TCP 200 bytes", 10: "CLOSE TCP", 11: "OPEN_UDP", 12: "UDP round trips",
         13: "CLOSE UDP", 14: "OPEN_UDP_LOCAL", 15: "CLOSE UDP_LOCAL"}

log = []                                     # (time, text) from the servers
t_start = time.time()


def note(text):
    log.append((time.time() - t_start, text))


# --- the echo servers --------------------------------------------------------
def tcp_server(port):
    ls = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    ls.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    ls.bind(("0.0.0.0", port))
    ls.listen(4)
    while True:
        c, addr = ls.accept()
        threading.Thread(target=tcp_client, args=(c, addr), daemon=True).start()


def tcp_client(c, addr):
    c.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    note(f"tcp connect from {addr[0]}:{addr[1]}")
    time.sleep(1.0)
    c.sendall(b"!")
    note("tcp sent '!'")
    n = 0
    try:
        while True:
            d = c.recv(4096)
            if not d:
                break
            n += len(d)
            c.sendall(d)
    except OSError as e:
        note(f"tcp error {e}")
    note(f"tcp closed after {n} bytes echoed")
    c.close()


def udp_server(port):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("0.0.0.0", port))
    n = 0
    while True:
        d, addr = s.recvfrom(2048)
        if n == 0:
            note(f"udp first datagram from {addr[0]}:{addr[1]}")
        n += 1
        s.sendto(d, addr)


def local_ip_towards(host):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.connect((host, 9))
    ip = s.getsockname()[0]
    s.close()
    return ip


# --- build -------------------------------------------------------------------
def build(ip, tcp, udp):
    BUILD.mkdir(exist_ok=True)
    (BUILD / "net_cfg.inc").write_text(
        f'.define NET_HOST "{ip}"\nTCP_PORT = {tcp}\nUDP_PORT = {udp}\n')
    obj, prg = BUILD / "net_probe.o", BUILD / "net_probe.prg"
    subprocess.run([CC65 / "ca65", "-I", BUILD, "-o", obj, HERE / "net_probe.s"], check=True)
    subprocess.run([CC65 / "ld65", "-C", REPO / "demos" / "lib" / "demo.cfg", "-o", prg, obj], check=True)
    return prg


# --- the two kinds of board --------------------------------------------------
class Elite:
    def __init__(self, host):
        self.host = host

    def http(self, method, path, body=None):
        req = urllib.request.Request(f"http://{self.host}{path}", data=body, method=method)
        if body is not None:
            req.add_header("Content-Type", "application/octet-stream")
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.read()

    def run(self, prg):
        self.http("POST", "/v1/runners:run_prg", prg.read_bytes())

    def readmem(self, addr, n):
        return self.http("GET", f"/v1/machine:readmem?address={addr:04X}&length={n}")


class C64U:
    def __init__(self, host, trx, ftpdir):
        os.environ["C64U_HOST"] = host
        sys.path.insert(0, str(Path(trx) / "tools"))
        import c64u
        self.c64u, self.host, self.dir = c64u, host, ftpdir

    def run(self, prg):
        with ftplib.FTP(self.host, timeout=30) as ftp:
            ftp.login()
            try:
                ftp.mkd(self.dir)
            except ftplib.error_perm:
                pass
            ftp.cwd(self.dir)
            ftp.storbinary("STOR net_probe.prg", io.BytesIO(prg.read_bytes()))
        st, d = self.c64u.call("PUT", "/v1/runners:run_prg", {"file": f"{self.dir}/net_probe.prg"})
        if st != 200:
            raise SystemExit(f"run_prg: {st} {d[:160]!r}")

    def readmem(self, addr, n):
        out = b""
        while len(out) < n:                  # in pieces, whatever the API's limit
            k = min(256, n - len(out))
            st, d = self.c64u.call("GET", "/v1/machine:readmem",
                                   {"address": str(addr + len(out)), "length": str(k)})
            out += base64.b64decode(json.loads(d)["result"]["data"])
        return out


# --- report ------------------------------------------------------------------
def u32(b, o):
    return int.from_bytes(b[o:o + 4], "little")


def cycles(b, o):
    return 0xFFFFFFFF - u32(b, o)


def cstr(b):
    return b.split(b"\0", 1)[0].decode("latin-1")


def rounds_report(res, base, hz, label):
    ms = lambda c: c * 1000 / hz
    tot = [ms(cycles(res, base + 4 * i)) for i in range(32)]
    wr = [ms(cycles(res, base + 0x80 + 4 * i)) for i in range(32)]
    reads = list(res[base + 0x100:base + 0x120])
    got = list(res[base + 0x120:base + 0x140])
    ok = [t for t, g in zip(tot, got) if g]
    print(f"  {label}: {sum(got)}/32 echoes came back")
    if ok:
        print(f"    round trip ms: min {min(ok):.1f}  median {statistics.median(ok):.1f}  max {max(ok):.1f}")
    print(f"    WRITE ms:      min {min(wr):.2f}  median {statistics.median(wr):.2f}  max {max(wr):.2f}")
    print(f"    READs a round: {reads}")
    return sum(got)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("host")
    ap.add_argument("--board", choices=("elite", "c64u"), default="elite")
    ap.add_argument("--tcp", type=int, default=6464)
    ap.add_argument("--udp", type=int, default=6465)
    ap.add_argument("--trx", default=r"D:\Repos\TRX64-Ultimate-vicx")
    ap.add_argument("--dir", default="/SD/vicx-tests/net")
    ap.add_argument("--timeout", type=float, default=60)
    ap.add_argument("--raw", help="also save the 2.5 KB of results to this file")
    a = ap.parse_args()

    ip = local_ip_towards(a.host)
    for f, p in ((tcp_server, a.tcp), (udp_server, a.udp)):
        threading.Thread(target=f, args=(p,), daemon=True).start()
    prg = build(ip, a.tcp, a.udp)
    print(f"echo server on {ip}: TCP {a.tcp}, UDP {a.udp}")

    board = Elite(a.host) if a.board == "elite" else C64U(a.host, a.trx, a.dir)
    board.run(prg)
    time.sleep(3)                            # the reset clears the old results
    deadline = time.time() + a.timeout
    while True:
        time.sleep(1)
        try:
            if board.readmem(0xC001, 1)[0] == 0xAA:
                break
        except OSError:
            pass
        if time.time() > deadline:
            print("the probe did not finish; partial results:")
            break
    res = board.readmem(0xC000, 0xA00)
    if a.raw:
        Path(a.raw).write_bytes(res)

    hz = PAL_HZ if res[2] else NTSC_HZ
    ms = lambda c: c * 1000 / hz
    print(f"ID register ${res[0]:02X} ({'UCI there' if res[0] == 0xC9 else 'NO UCI'}), "
          f"{'PAL' if res[2] else 'NTSC'}")
    for n, name in STEPS.items():
        b = 0x100 + n * 0x40
        rl, reply, status = res[b], res[b + 1:b + 1 + min(res[b], 32)], cstr(res[b + 0x21:b + 0x40])
        if not status and not rl:
            continue
        err = " [error bit]" if res[0x10 + n] else ""
        shown = reply.decode("latin-1") if n == 2 else reply.hex(" ")
        print(f"{n:2} {name:22} status {status!r:36} reply ({rl}) {shown}{err}")
    if res[0x100 + 4 * 0x40] >= 12:
        r = res[0x100 + 4 * 0x40 + 1:]
        print(f"   board address {'.'.join(map(str, r[0:4]))}, mask {'.'.join(map(str, r[4:8]))}, "
              f"gateway {'.'.join(map(str, r[8:12]))}")
    t = 0x500
    print(f"step 6: a READ with nothing waiting took {ms(cycles(res, t)):.1f} ms")
    print(f"step 7: the '!' came after {ms(cycles(res, t + 4)):.0f} ms and "
          f"{int.from_bytes(res[t + 8:t + 10], 'little')} READs (the server waits 1000 ms)")
    ok = True
    if res[3]:
        ok &= rounds_report(res, 0x600, hz, "TCP") == 32
        n9 = res[t + 0x11]
        print(f"step 9: 200 bytes back: {n9}, {'all right' if res[t + 0x10] else 'NOT RIGHT'}, "
              f"{ms(cycles(res, t + 0x0C)):.1f} ms")
        ok &= bool(res[t + 0x10])
    else:
        ok = False
    if res[4]:
        rounds_report(res, 0x800, hz, "UDP")
    print("server log:")
    for when, text in log:
        print(f"  {when:6.2f} s  {text}")
    print("PASS: TCP works" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
