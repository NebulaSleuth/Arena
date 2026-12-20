# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Protocol 4 (the address check) in Arena's own code, without a board.

Runs the stock version's MENU build (src/build/arena64/arena64.prg, built
with VICX_DEMO_DEFS=MENU) in the Relay repo's 6502 simulator
(client/sim6502.py) against a relay it starts with --v4-only. uci_issue is
stubbed to RTS: the test takes each datagram from cbuf + 4, sends it, and
feeds the answer back into rbuf for on_read / menu_read.

Checks: HELLO (send_hello), QUERY (ask_page) and REGISTER (name_ok), each
from a new address with no cookie, get a CHALLENGE; Arena keeps the cookie
and the relay then serves the request (WELCOME, PAGE, KEY). A CHALLENGE
that is not 9 bytes is ignored; in the menu only the first CHALLENGE of a
question gives its try back and asks at once; REFUSED 2 shows UPDATE
ARENA in a lobby and in the menu.

    python tests/relay_v4.py [path to the Relay repo, default ../Relay]
"""
import atexit, shutil, socket, subprocess, sys, tempfile, time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RELAY_DIR = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT.parent / "Relay"
sys.path.insert(0, str(RELAY_DIR / "client"))
sys.path.insert(0, str(RELAY_DIR))
import sim6502
import protocol as P

B = ROOT / "src/build/arena64"
PORT = 16465
RELAY = ("127.0.0.1", PORT)
socks = []
tmp = tempfile.mkdtemp(prefix="arena-v4-")
relay = subprocess.Popen([sys.executable, str(RELAY_DIR / "relay.py"), "--v4-only", "--host", "127.0.0.1",
                          "--port", str(PORT), "--db", tmp + "/arena.db", "--registry", tmp + "/registry.db",
                          "--log", tmp + "/logs"], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)


@atexit.register
def cleanup():
    for k in socks:
        k.close()
    if relay.poll() is None:
        relay.terminate()
        try:
            relay.wait(5)
        except subprocess.TimeoutExpired:
            relay.kill()
            relay.wait()
    shutil.rmtree(tmp, ignore_errors=True)


time.sleep(1.5)
if relay.poll() is not None:
    sys.exit(f"the relay did not start (port {PORT} in use?):\n{relay.stderr.read().decode(errors='replace')}")

lbl = {}
for line in open(B / "arena64.lbl"):
    _, a, n = line.split()
    lbl[n[1:]] = int(a, 16)
c = sim6502.C64((B / "arena64.prg").read_bytes())
c.mem[lbl["uci_issue"]] = 0x60          # RTS: the test does the sending
ok = True


def check(what, cond):
    global ok
    print(("PASS " if cond else "FAIL ") + what)
    ok &= bool(cond)


def call(name):
    c.call(lbl[name])
    assert c.run(timeout=5), name


def stubbed(*names):
    """Run with these routines' first byte an RTS (put back after)."""
    class S:
        def __enter__(self):
            self.old = {n: c.mem[lbl[n]] for n in names}
            for n in names:
                c.mem[lbl[n]] = 0x60

        def __exit__(self, *a):
            for n, v in self.old.items():
                c.mem[lbl[n]] = v
    return S()


def mem(name, n=1, at=0):
    return bytes(c.mem[lbl[name] + at:lbl[name] + at + n])


def cookie():
    return mem("hello_cookie", 8)


def sent():
    """The datagram send_cbuf left: cbuf = length (3 + n), NET_T, WRITE, handle, data."""
    n = c.mem[lbl["cbuf"]] - 3
    return mem("cbuf", n, 4)


def new_address():
    """A new socket (a new address to the relay: challenged again), no cookie."""
    k = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    k.settimeout(2)
    socks.append(k)
    c.mem[lbl["hello_cookie"]:lbl["hello_cookie"] + 8] = bytes(8)
    return k


def exchange(k, d):
    k.sendto(d, RELAY)
    r, _ = k.recvfrom(2048)
    return r


def feed(r):
    rb = lbl["rbuf"]
    c.mem[rb] = len(r) & 0xFF
    c.mem[rb + 1] = len(r) >> 8
    c.mem[rb + 2:rb + 2 + len(r)] = r
    c.mem[lbl["rlen"]] = len(r) + 2


def msg_is(text):
    return c.x | c.y << 8 == lbl[text]


name = b"V4TEST"

# --- 1. the lobby: HELLO, CHALLENGE, HELLO with the cookie, WELCOME -----------
k = new_address()
c.mem[lbl["hello"] + 6:lbl["hello"] + 14] = name.ljust(8, b"\0")
c.mem[lbl["mode"]] = 2                   # MODE_NET
call("send_hello")
d = sent()
check(f"HELLO is 34 bytes, version 4, cookie zero ({len(d)}, v{d[1]})",
      len(d) == 34 and d[:2] == b"H\x04" and d[26:] == bytes(8))
r = exchange(k, d)
check(f"first HELLO answered with a CHALLENGE ({r[:1]!r}, {len(r)} bytes)", r[:1] == b"C" and len(r) == 9)
feed(b"C")                               # a short one first: ignored
call("on_read")
check("a 1-byte CHALLENGE leaves the cookie alone", cookie() == bytes(8))
c.mem[lbl["nf_send"]] = 0
feed(r)
call("on_read")
check("on_read kept the cookie", cookie() == r[1:])
check("and leaves the HELLO to its usual time (nf_send untouched)", c.mem[lbl["nf_send"]] == 0)
call("send_hello")
d = sent()
check("the next HELLO carries the cookie", d[26:] == r[1:])
r = exchange(k, d)
check(f"the relay WELCOMEs it ({r[:1]!r}, version {r[1] if len(r) > 1 else '?'})", r[:1] == b"W" and r[1] == 4)
k.sendto(b"B", RELAY)                    # BYE: out of the lobby
with stubbed("net_refused"):
    feed(b"R\x02")
    call("on_read")
    check("REFUSED 2 in a lobby: UPDATE ARENA", msg_is("m_update"))
    feed(b"R\x05")
    call("on_read")
    check("REFUSED 5 still: THE NAME IS TAKEN", msg_is("m_taken"))

# --- 2. the menu: QUERY (the leaderboard) -----------------------------------
c.mem[lbl["mode"]] = 0
c.mem[lbl["cfg"]:lbl["cfg"] + 8] = name.ljust(8, b"\0")
c.mem[lbl["lb_page"]] = 0
k = new_address()
call("ask_page")
call("send_ask")
d = sent()
check(f"QUERY is 22 bytes, cookie zero ({len(d)})", len(d) == 22 and d[:1] == b"Q" and d[14:] == bytes(8))
tries = c.mem[lbl["ask_tries"]]
r = exchange(k, d)
check(f"QUERY answered with a CHALLENGE ({r[:1]!r})", r[:1] == b"C")
c.mem[lbl["nf_send"]] = 0
feed(r)
call("menu_read")
check("menu_read kept the cookie", cookie() == r[1:])
check("gave the try back and asks at once", c.mem[lbl["ask_tries"]] == tries - 1 and c.mem[lbl["nf_send"]] == 25)
check("still waiting for P", c.mem[lbl["ask_want"]] == ord("P"))
call("send_ask")
d = sent()
check("the QUERY again, with the cookie", len(d) == 22 and d[14:] == r[1:])
tries = c.mem[lbl["ask_tries"]]
c.mem[lbl["nf_send"]] = 0
feed(b"C" + bytes(range(1, 9)))          # a second CHALLENGE for the same question
call("menu_read")
check("a second CHALLENGE: the cookie kept, but no try back and no hurry",
      cookie() == bytes(range(1, 9)) and c.mem[lbl["ask_tries"]] == tries and c.mem[lbl["nf_send"]] == 0)
c.mem[lbl["hello_cookie"]:lbl["hello_cookie"] + 8] = r[1:]
r = exchange(k, d)
check(f"the relay answers with a PAGE ({r[:1]!r})", r[:1] == b"P")

# --- 3. the menu: REGISTER, from name_ok ---------------------------------------
k = new_address()
c.mem[lbl["net_up"]] = 1
c.mem[lbl["cfg"]:lbl["cfg"] + 16] = bytes(16)   # no name yet
c.mem[lbl["nbuf"]:lbl["nbuf"] + 8] = name.ljust(8, b"\0")
call("name_ok")
check(f"name_ok asks for a KEY, ask_len 17 ({c.mem[lbl['ask_len']]})",
      c.mem[lbl["ask_want"]] == ord("K") and c.mem[lbl["ask_len"]] == 17)
call("send_ask")
d = sent()
check(f"REGISTER is 17 bytes, the name, cookie zero ({len(d)})",
      len(d) == 17 and d[:1] == b"N" and d[1:9] == name.ljust(8, b"\0") and d[9:] == bytes(8))
r = exchange(k, d)
check(f"REGISTER answered with a CHALLENGE ({r[:1]!r})", r[:1] == b"C")
feed(r)
call("menu_read")
check("menu_read kept the cookie and asks at once", cookie() == r[1:] and c.mem[lbl["nf_send"]] == 25)
call("send_ask")
d = sent()
check("the REGISTER again, with the cookie", len(d) == 17 and d[9:] == r[1:])
r = exchange(k, d)
check(f"the relay answers with a KEY ({r[:1]!r}, status {r[1] if len(r) > 1 else '?'})", r[:1] == b"K" and r[1] == 0)

# --- 4. REFUSED in the menu, and a version 3 HELLO -----------------------------
r = exchange(k, P.hello("OLD", version=3))
check(f"the relay refuses a version 3 HELLO with REFUSED 2 ({r[:2]!r})", r[:1] == b"R" and r[1] == 2)
c.mem[lbl["ask_want"]] = ord("P")
with stubbed("back_main", "net_msg"):
    feed(r)
    call("menu_read")
    check("REFUSED 2 while asking: the question dropped, UPDATE ARENA",
          c.mem[lbl["ask_want"]] == 0 and msg_is("m_update"))

print("ALL PASS" if ok else "SOME FAILED")
sys.exit(0 if ok else 1)
