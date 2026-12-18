# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Protocol 4 (the address check) in Arena's own code, without a board.

Runs the stock version's MENU build (src/build/arena64/arena64.prg, built
with VICX_DEMO_DEFS=MENU) in the Relay repo's 6502 simulator against a
relay it starts with --v4-only. uci_issue is stubbed to RTS: the test
takes each datagram from cbuf + 4, sends it, and feeds the answer back
into rbuf for on_read / menu_read. Checks HELLO, QUERY and REGISTER: the
first gets a CHALLENGE, the cookie is kept and the request goes again at
once, and the relay then serves it.

    python tests/relay_v4.py [path to the Relay repo, default ../Relay]
"""
import atexit, socket, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RELAY_DIR = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT.parent / "Relay"
sys.path.insert(0, str(RELAY_DIR / "client"))
sys.path.insert(0, str(RELAY_DIR))
import sim6502
import protocol as P

B = str(ROOT / "src/build/arena64") + "/"
PORT = 16465
tmp = tempfile.mkdtemp()
relay = subprocess.Popen([sys.executable, str(RELAY_DIR / "relay.py"), "--v4-only", "--host", "127.0.0.1",
                          "--port", str(PORT), "--db", tmp + "/arena.db", "--registry", tmp + "/registry.db",
                          "--log", tmp + "/logs"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
atexit.register(relay.terminate)
time.sleep(1.5)

lbl = {}
for line in open(B + "arena64.lbl"):
    _, a, n = line.split()
    lbl[n[1:]] = int(a, 16)
prg = open(B + "arena64.prg", "rb").read()
c = sim6502.C64(prg)
c.mem[lbl["uci_issue"]] = 0x60          # RTS: the test does the sending
RELAY = ("127.0.0.1", PORT)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(2)
ok = True


def check(what, cond):
    global ok
    print(("PASS " if cond else "FAIL ") + what)
    ok &= bool(cond)


def call(name):
    c.call(lbl[name])
    assert c.run(timeout=5), name


def sent():
    """The datagram send_cbuf left: cbuf = length (3 + n), NET_T, WRITE, handle, data."""
    n = c.mem[lbl["cbuf"]] - 3
    return bytes(c.mem[lbl["cbuf"] + 4:lbl["cbuf"] + 4 + n])


def exchange(d):
    s.sendto(d, RELAY)
    r, _ = s.recvfrom(2048)
    return r


def feed(r):
    rb = lbl["rbuf"]
    c.mem[rb] = len(r) & 0xFF
    c.mem[rb + 1] = len(r) >> 8
    c.mem[rb + 2:rb + 2 + len(r)] = r
    c.mem[lbl["rlen"]] = len(r) + 2


def drain():
    s.settimeout(0.3)
    try:
        while True:
            s.recvfrom(2048)
    except socket.timeout:
        pass
    s.settimeout(2)


# --- 1. the lobby: HELLO, CHALLENGE, HELLO with the cookie, WELCOME -----------
name = b"V4TEST"
h = lbl["hello"]
c.mem[h + 6:h + 14] = name.ljust(8, b"\0")
c.mem[lbl["mode"]] = 2                   # MODE_NET
call("send_hello")
d = sent()
check(f"HELLO is 34 bytes, version 4, cookie zero ({len(d)}, v{d[1]})",
      len(d) == 34 and d[:2] == b"H\x04" and d[26:] == bytes(8))
r = exchange(d)
check(f"first HELLO answered with a CHALLENGE ({r[:1]!r}, {len(r)} bytes)", r[:1] == b"C" and len(r) == 9)
c.mem[lbl["nf_send"]] = 0
feed(r)
call("on_read")
check("on_read kept the cookie", bytes(c.mem[lbl["hello_cookie"]:lbl["hello_cookie"] + 8]) == r[1:])
check("and asked for the HELLO at once (nf_send 25)", c.mem[lbl["nf_send"]] == 25)
call("send_hello")
d = sent()
check("the second HELLO carries the cookie", d[26:] == r[1:])
r = exchange(d)
check(f"the relay WELCOMEs it ({r[:1]!r}, version {r[1] if len(r) > 1 else '?'})", r[:1] == b"W" and r[1] == 4)
s.sendto(b"B", RELAY)                    # BYE: out of the lobby
drain()

# --- 2. the menu: QUERY (leaderboard) and REGISTER with the cookie -------------
c.mem[lbl["mode"]] = 0
cfg = lbl["cfg"]
c.mem[cfg:cfg + 8] = name.ljust(8, b"\0")
c.mem[lbl["lb_page"]] = 0
c.mem[lbl["hello_cookie"]:lbl["hello_cookie"] + 8] = bytes(8)   # a fresh session
s.close()
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)               # a new address: challenged again
s.settimeout(2)
call("ask_page")
call("send_ask")
d = sent()
check(f"QUERY is 22 bytes, cookie zero ({len(d)})", len(d) == 22 and d[:1] == b"Q" and d[14:] == bytes(8))
tries = c.mem[lbl["ask_tries"]]
r = exchange(d)
check(f"QUERY answered with a CHALLENGE ({r[:1]!r})", r[:1] == b"C")
c.mem[lbl["nf_send"]] = 0
feed(r)
call("menu_read")
check("menu_read kept the cookie", bytes(c.mem[lbl["hello_cookie"]:lbl["hello_cookie"] + 8]) == r[1:])
check("gave the try back and asks at once", c.mem[lbl["ask_tries"]] == tries - 1 and c.mem[lbl["nf_send"]] == 25)
check("still waiting for P", c.mem[lbl["ask_want"]] == ord("P"))
call("send_ask")
d = sent()
check("the QUERY again, with the cookie", len(d) == 22 and d[14:] == r[1:])
r = exchange(d)
check(f"the relay answers with a PAGE ({r[:1]!r})", r[:1] == b"P")

# REGISTER, as name_ok's @new builds it, the cookie already known
ab = lbl["ask_buf"]
c.mem[ab] = ord("N")
c.mem[ab + 1:ab + 9] = name.ljust(8, b"\0")
c.mem[lbl["ask_len"]] = 1 + 8 + 8
c.mem[lbl["ask_want"]] = ord("K")
c.mem[lbl["ask_tries"]] = 0
call("send_ask")
d = sent()
check(f"REGISTER is 17 bytes with the cookie ({len(d)})", len(d) == 17 and d[9:] == bytes(c.mem[lbl["hello_cookie"]:lbl["hello_cookie"] + 8]))
r = exchange(d)
check(f"the relay answers with a KEY ({r[:1]!r}, status {r[1] if len(r) > 1 else '?'})", r[:1] == b"K" and r[1] == 0)

# --- 3. a version 3 HELLO is refused (the relay really is v4-only) ------------
r = exchange(P.hello("OLD", version=3))
check(f"a version 3 HELLO gets REFUSED 2 ({r[:2]!r})", r[:1] == b"R" and r[1] == 2)
print("ALL PASS" if ok else "SOME FAILED")
sys.exit(0 if ok else 1)
