#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Build the arena for VIC-X (arena.s).

  python build.py              art conversion, REU image, PRG, disk
  python build.py --check      also run it headless and save a
                               screenshot as build/arena-check.png

The game is a PRG plus an REU image that holds its pictures, tiles and
palettes (XRAM is the REU's memory).  The artwork is art/*.png, drawn by
../tools/gen_arena.py (committed, so building needs no Pillow).  Run it in
the GTK fork of VICE with:

  x64sc -vicx -reu -reusize 2048 -reuimage build/arena.reu build/arena.prg

or from its disk image (build/arena.d64), where the game loads its own
data into XRAM before it starts:

  x64sc -vicx -reu -reusize 2048 build/arena.d64

Trimmed from VIC-X's demos/build.py to the arena only (VENDORED.md).
"""

import argparse
import json
import math
import os
import subprocess
import sys
import zlib
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
import lzpack  # noqa: E402
import d64write  # noqa: E402

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
BUILD = HERE / "build"
ART = HERE / "art"                  # prepared artwork (committed)
TOOLS = REPO / "tools"

CC65 = os.environ.get("VICX_CC65", r"D:\Repos\TimeWarrior\tools\cc65\bin")
X64SC = os.environ.get("VICX_X64SC", r"D:\Repos\vice-vicx\vice\build-headless\src\x64sc.exe")
DLLDIR = os.environ.get("VICX_DLLDIR", r"C:\msys64\ucrt64\bin")

REU_SIZE = 2 * 1024 * 1024          # -reusize 2048
SIG_XRAM = REU_SIZE - 16            # the demo's signature once its data is in XRAM
BLOCK = 8192                        # data file blocks (unpacked size)
C1541 = os.environ.get("VICX_C1541", r"D:\Repos\vice-vicx\vice\build-headless\src\c1541.exe")
D64_BYTES = 664 * 254               # free space on a 1541 disk

# (png, folder) -> converter arguments
CONVERSIONS = [
    # the arena game (art from ../tools/gen_arena.py): palette banks 1 back,
    # 2-5 the ships (one per player, build.py recolours bank 2), 6 bullets,
    # 7 explosions, entries 128-255 the arena's walls and rocks
    ("arena_back", ART, ["--mode", "tiles4", "--bank", "1"]),
    ("arena_front", ART, ["--mode", "tiles8", "--tile", "16", "--palbase", "128", "--colours", "128"]),
    ("arena_ship", ART, ["--mode", "sprites4", "--sprite", "32x32", "--bank", "2"]),
    ("arena_bullets", ART, ["--mode", "sprites4", "--sprite", "8x8", "--bank", "6"]),
    ("arena_boom", ART, ["--mode", "sprites4", "--sprite", "32x32", "--bank", "7"]),
]

# demo -> assets in its REU image: (symbol, file in build/ or art/)
DEMOS = {
    "arena": [
        ("BACK_TILES", "arena_back.tiles"), ("BACK_MAP", "arena_back.map"), ("BACK_PAL", "arena_back.pal"),
        ("FRONT_TILES", "arena_front.tiles"), ("FRONT_MAP", "arena_front.map"),
        ("FRONT_PAL", "arena_front.pal"),
        ("SHIP_SPR", "arena_ship.spr"), ("SHIP_PALS", "arena_ship_pals.bin"),
        ("BULLET_SPR", "arena_bullets.spr"), ("BULLET_PAL", "arena_bullets.pal"),
        ("BOOM_SPR", "arena_boom.spr"), ("BOOM_PAL", "arena_boom.pal"),
        ("SOLID", "arena_solid.bin"), ("REPLAY_DATA", "arena_replay.bin"),
    ],
}

ARENA_HUES = (190, 55, 0, 120)     # players' colours (tools/gen_arena.py PLAYER_HUES)
ARENA_SPEED = 5.0                   # top speed, pixels a step
ARENA_DRAG = 32                     # velocity loses 1/32 a step: accel = speed / 32
ARENA_SHOT = 8.0                    # bullet speed, pixels a step
ARENA_NOSE = 14                     # where a bullet starts, pixels ahead of the centre


def arena_files():
    """build/arena_ship_pals.bin (palette banks 2-5: the ship's palette with
    its blue trim turned to each player's colour) and arena_solid.bin (the
    map's 64x64 cells, 1 = solid, from art/arena.json)."""
    import colorsys
    pal = (BUILD / "arena_ship.pal").read_bytes()
    out = bytearray()
    for hue in ARENA_HUES:
        out += bytes(4)                             # entry 0 of the bank: transparent
        for k in range(15):
            r, g, b = (pal[4 * k:4 * k + 3] + bytes(3))[:3]
            h, s, v = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)
            if s > 0.3 and 0.47 <= h <= 0.67:       # the blue trim
                r, g, b = (round(c * 255) for c in colorsys.hsv_to_rgb(hue / 360, s, v))
            out += bytes((r, g, b, 0))
    (BUILD / "arena_ship_pals.bin").write_bytes(out)
    info = json.loads((ART / "arena.json").read_text())
    (BUILD / "arena_solid.bin").write_bytes(bytes(int(c) for row in info["solid"] for c in row))
    (BUILD / "arena_replay.bin").write_bytes(arena_replay())
    host, port = os.environ.get("ARENA_RELAY", "192.168.1.181:6465").rsplit(":", 1)
    return [f'.define RELAY_HOST "{host}"', f"RELAY_PORT = {int(port)}", *arena_player()]


def arena_player():
    """NET builds until the menus (M6) ask: the player's name (ARENA_NAME,
    default C64), group code (ARENA_GROUP, default none: quick match) and
    the name's token (ARENA_TOKEN, 16 hex digits; none: a guest)."""
    name = os.environ.get("ARENA_NAME", "C64").upper()[:8]
    group = os.environ.get("ARENA_GROUP", "").upper()[:4]
    token = bytes.fromhex(os.environ.get("ARENA_TOKEN", "")) or bytes(8)   # the name's (stats.py register)
    if len(token) != 8:
        raise SystemExit("ARENA_TOKEN: 16 hex digits")
    return [f'.define ARENA_NAME "{name}"', f'.define ARENA_GROUP "{group}"',
            ".macro ARENA_TOKEN", "        .byte " + ", ".join(f"${v:02X}" for v in token), ".endmacro"]


def arena_replay():
    """For REPLAY builds: ARENA_REPLAY names a relay session's .replay file
    (its .log beside it). Packed as seed (2), players, steps (2), sums (2),
    4 bytes a step, then step (2) and checksum (2) for each checksum that
    ARENA_SLOT's machine reported (default: the first slot that reported
    any). Without ARENA_REPLAY: an empty replay."""
    path = os.environ.get("ARENA_REPLAY")
    if not path:
        return bytes(7)
    lines = Path(path).read_text().splitlines()
    head = json.loads(lines[0])
    rows = [bytes.fromhex(l) for l in lines[1:] if l.strip()]
    sums = {}
    for l in Path(path).with_suffix(".log").read_text().splitlines():
        e = json.loads(l)
        if e.get("event") == "sum":
            sums.setdefault(e["slot"], []).append((e["step"], e["sum"]))
    slot = int(os.environ["ARENA_SLOT"]) if "ARENA_SLOT" in os.environ else min(sums, default=0)
    mine = sorted(sums.get(slot, []))
    out = bytearray((head["seed"] & 0xFFFF).to_bytes(2, "little") + bytes([head["players"]]))
    out += len(rows).to_bytes(2, "little") + len(mine).to_bytes(2, "little")
    for r in rows:
        out += r
    for step, total in mine:
        out += step.to_bytes(2, "little") + total.to_bytes(2, "little")
    if 0x8800 + len(out) > 0xC000:
        raise SystemExit(f"the replay is {len(out)} bytes: more than fits from $8800 to $C000")
    print(f"arena replay: {len(rows)} steps, {len(mine)} checksums of slot {slot}")
    return bytes(out)


def arena_arrows():
    """The off-screen opponent arrows: 8 directions (0 up, then clockwise in
    45 degree steps), each 16 rows of 16 pixels as 16-bit masks, left pixel
    in the top bit. A bold arrow, rotated and sampled 4x4 per pixel."""
    pts = [(0, -7.5), (7, 0), (2.6, 0), (2.6, 7), (-2.6, 7), (-2.6, 0), (-7, 0)]

    def inside(poly, x, y):
        c = False
        for i in range(len(poly)):
            (x1, y1), (x2, y2) = poly[i], poly[i - 1]
            if (y1 > y) != (y2 > y) and x < x1 + (y - y1) * (x2 - x1) / (y2 - y1):
                c = not c
        return c
    out = []
    for d in range(8):
        a = math.radians(45 * d)
        poly = [(x * math.cos(a) - y * math.sin(a), x * math.sin(a) + y * math.cos(a)) for x, y in pts]
        rows = []
        for y in range(16):
            v = 0
            for x in range(16):
                n = sum(inside(poly, x - 8 + (i + 0.5) / 4, y - 8 + (j + 0.5) / 4)
                        for i in range(4) for j in range(4))
                v = (v << 1) | (n >= 7)
            rows.append(v)
        out.append(rows)
    return out


def arena_tables(path):
    """tables.inc for the arena: per heading (0-15, 22.5 degrees clockwise
    from up) the thrust, the bullet's velocity and start, the sprite frame and
    flips; the heading each joystick position asks for; the spawn points.
    Positions and speeds are in 1/64 pixel, so a 16-bit position wraps with
    the 1024-pixel world."""
    info = json.loads((ART / "arena.json").read_text())
    lines = ["; tables.inc - generated by build.py for the arena game", ""]

    def words(name, vals):
        vals = [round(v) & 0xFFFF for v in vals]
        lines.append(f"{name}_lo: .byte " + ", ".join(f"${v & 0xFF:02X}" for v in vals))
        lines.append(f"{name}_hi: .byte " + ", ".join(f"${v >> 8:02X}" for v in vals))
    dx = [math.sin(math.radians(22.5 * h)) for h in range(16)]
    dy = [-math.cos(math.radians(22.5 * h)) for h in range(16)]
    acc = ARENA_SPEED * 64 / ARENA_DRAG
    words("acc_x", [acc * v for v in dx])
    words("acc_y", [acc * v for v in dy])
    words("shot_x", [ARENA_SHOT * 64 * v for v in dx])
    words("shot_y", [ARENA_SHOT * 64 * v for v in dy])
    words("nose_x", [ARENA_NOSE * 64 * v for v in dx])
    words("nose_y", [ARENA_NOSE * 64 * v for v in dy])
    frame, flip = [], []
    for h in range(16):                 # frames 0-4 turn up to right; flips do the rest
        if h <= 4:
            frame.append(h); flip.append(0)
        elif h <= 8:
            frame.append(8 - h); flip.append(0x80)            # flip Y
        elif h <= 12:
            frame.append(h - 8); flip.append(0xC0)            # flip X and Y
        else:
            frame.append(16 - h); flip.append(0x40)           # flip X
    lines.append("spr_frame: .byte " + ", ".join(map(str, frame)))
    lines.append("spr_flip:  .byte " + ", ".join(f"${v:02X}" for v in flip))
    joy = []                            # bits: 1 up, 2 down, 4 left, 8 right
    for j in range(16):
        x = (1 if j & 8 else 0) - (1 if j & 4 else 0)
        y = (1 if j & 2 else 0) - (1 if j & 1 else 0)
        joy.append(0xFF if x == 0 and y == 0 else round(math.degrees(math.atan2(x, -y)) / 22.5) % 16)
    lines.append("joy_head:  .byte " + ", ".join(f"${v:02X}" for v in joy))
    lines.append("arrow_mask:                     ; 8 directions x 16 rows, left byte first")
    for rows in arena_arrows():
        lines.append("    .byte " + ", ".join(f"${b:02X}" for r in rows for b in (r >> 8, r & 255)))
    sp = info["spawns"]
    lines.append(f"SPAWNS = {len(sp)}")
    words("spawn_x", [x * 64 for x, _ in sp])
    words("spawn_y", [y * 64 for _, y in sp])
    path.write_text("\n".join(lines) + "\n", newline="\n")


PREPACK = {"arena": arena_files}


def run(cmd, **kw):
    subprocess.run([str(c) for c in cmd], check=True, **kw)


def make_assets():
    for name, folder, args in CONVERSIONS:
        run([sys.executable, TOOLS / "png2vicx.py", folder / f"{name}.png", "-o", BUILD / name] + args)


def pack(demo, assets):
    """Write build/<demo>.reu and build/<demo>/assets.inc."""
    image = bytearray(REU_SIZE)
    lines = [f"; assets.inc - XRAM addresses of the {demo} demo's data (generated by build.py)", ""]
    if demo in PREPACK:
        lines += PREPACK[demo]()
    pos = 0
    for item in assets:
        sym, fname = item[:2]
        if len(item) > 2:                       # an alignment of its own
            pos = (pos + item[2] - 1) & ~(item[2] - 1)
        path = BUILD / fname if (BUILD / fname).exists() else ART / fname
        data = path.read_bytes()
        if pos + len(data) > REU_SIZE:
            raise SystemExit(f"{demo}: assets do not fit in {REU_SIZE} bytes")
        image[pos:pos + len(data)] = data
        lines.append(f"{sym:<14}= ${pos:06X}")
        lines.append(f"{sym + '_LEN':<14}= {len(data)}")
        end = pos + len(data)
        pos = (pos + len(data) + 0xFF) & ~0xFF

    # the data file for loading from disk: the used part of the image, in
    # packed 8 KB blocks
    out = bytearray(b"VX")
    blocks = 0
    max_packed = 0
    for a in range(0, end, BLOCK):
        raw = bytes(image[a:min(a + BLOCK, end)])
        packed = lzpack.pack(raw)
        max_packed = max(max_packed, len(packed))
        out += len(packed).to_bytes(2, "little") + a.to_bytes(3, "little")
        out += len(raw).to_bytes(2, "little") + packed
        blocks += 1
    out += b"\0\0"
    if blocks > 223:
        raise SystemExit(f"{demo}: {blocks} blocks; the progress bar handles up to 223")
    (BUILD / f"{demo}.dat").write_bytes(out)

    # name and checksum: a changed build loads its data again, even where
    # XRAM still holds an older build's (the MiSTer keeps the REU over resets)
    sig = f"{demo.upper()[:9]:<9} {zlib.crc32(bytes(image[:end])) & 0xFFFFFF:06X}".encode("ascii")
    image[SIG_XRAM:SIG_XRAM + 16] = sig        # a preloaded image needs no loading
    name = f"{demo.upper()}.DAT"
    lines += ["", f"SIG_XRAM      = ${SIG_XRAM:06X}", f"DATA_BLOCKS   = {blocks}",
              f"DATA_MAX_PACKED = {max_packed}",   # the largest block, packed (LD_IN_FIT)
              f"DATA_NAME_LEN = {len(name) + 4}",
              ".pushseg", ".rodata",
              f'data_name:    .byte "{name},S,R"',
              f'demo_sig:     .byte "{sig.decode()}"',
              f"REU_NAME_LEN  = {len(demo) + 4}",
              f'reu_name:     .byte "{demo}.reu"',      # ASCII, for the Ultimate's UCI
              f"REU_IMAGE_LEN = {REU_SIZE}",
              ".popseg"]
    (BUILD / f"{demo}.reu").write_bytes(image)
    inc = BUILD / demo
    inc.mkdir(exist_ok=True)
    (inc / "assets.inc").write_text("\n".join(lines) + "\n", newline="\n")
    if demo in EXTRAS:
        EXTRAS[demo](inc)
    return pos


EXTRAS = {"arena": lambda d: arena_tables(d / "tables.inc")}


def assemble(demo):
    obj = BUILD / f"{demo}.o"
    prg = BUILD / f"{demo}.prg"
    defs = [x for d in os.environ.get("VICX_DEMO_DEFS", "").split() for x in ("-D", d)]
    run([Path(CC65) / "ca65", "-g", *defs, "-I", REPO / "include", "-I", HERE / "lib", "-I", BUILD / demo,
         "-o", obj, HERE / f"{demo}.s"])
    run([Path(CC65) / "ld65", "-C", HERE / "lib" / "demo.cfg", "-Ln", BUILD / f"{demo}.lbl", "-o", prg, obj])
    return prg


def mgl(demo):
    """build/<demo>.mgl: a MiSTer launcher that loads the C64X core, then
    <demo>.reu into the REU and <demo>.prg, from games/C64X/vicx-demos; the
    demo finds its data already in XRAM and starts at once."""
    (BUILD / f"{demo}.mgl").write_text(
        "<mistergamedescription>\n"
        "  <rbf>_Computer/C64X</rbf>\n"
        f'  <file delay="2" type="f" index="1" path="vicx-demos/{demo}.reu"/>\n'
        f'  <file delay="4" type="f" index="1" path="vicx-demos/{demo}.prg"/>\n'
        "</mistergamedescription>\n", newline="\n")


def disk(demo, prg):
    """build/<demo>.d64 (or .d81 when the data needs more than a 1541 disk):
    the PRG first, so it autostarts, then the data file."""
    dat = BUILD / f"{demo}.dat"
    kind = "d64" if prg.stat().st_size + dat.stat().st_size < D64_BYTES - 2048 else "d81"
    image = BUILD / f"{demo}.{kind}"
    for old in (BUILD / f"{demo}.d64", BUILD / f"{demo}.d81"):
        old.unlink(missing_ok=True)
    if kind == "d64":
        # the data file's sectors ~122 ms apart, what the fast loader needs
        # between two (tools/d64write.py); the 1581 reads whole tracks
        d64write.write(image, f"VIC-X {demo.upper()}", "VX",
                       [(demo.upper(), "prg", prg.read_bytes(), 10),
                        (f"{demo.upper()}.DAT", "seq", dat.read_bytes(), "122ms")])
        return image
    env = dict(os.environ)
    env["PATH"] = DLLDIR + os.pathsep + env.get("PATH", "")
    run([C1541, "-format", f"vic-x {demo},vx", kind, image,
         "-write", prg, demo, "-write", dat, f"{demo}.dat,s"], stdout=subprocess.DEVNULL, env=env)
    return image


def check(demo, prg, cycles, ntsc=False):
    shot = BUILD / f"{demo}-check{'-ntsc' if ntsc else ''}.png"
    env = dict(os.environ)
    env["PATH"] = DLLDIR + os.pathsep + env.get("PATH", "")
    data = Path(X64SC).parents[2] / "data"
    cmd = [X64SC, "-default", "-warp", "-sounddev", "dummy", "-autostartprgmode", "1",
           "-directory", data, "-vicx", "-reu", "-reusize", "2048",
           "-reuimage", BUILD / f"{demo}.reu", "-limitcycles", str(cycles),
           "-exitscreenshot", shot, "-autostart", prg]
    if ntsc:
        cmd[2:2] = ["-ntsc"]          # after -default, which would reset it
    subprocess.run([str(c) for c in cmd], env=env, capture_output=True, cwd=BUILD, timeout=600)
    return shot


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("demos", nargs="*", help="what to build (default and only: arena)")
    ap.add_argument("--check", action="store_true", help="run it headless and save a screenshot")
    ap.add_argument("--cycles", type=int, default=12000000, help="cycles to run for --check")
    ap.add_argument("--ntsc", action="store_true", help="run --check as an NTSC machine")
    ap.add_argument("--skip-art", action="store_true", help="reuse the converted art in build/")
    args = ap.parse_args()

    BUILD.mkdir(exist_ok=True)
    if not args.skip_art:
        make_assets()
    for demo in args.demos or DEMOS:
        used = pack(demo, DEMOS[demo])
        prg = assemble(demo)
        image = disk(demo, prg)
        mgl(demo)
        print(f"{demo}: {prg.name}, {prg.stat().st_size} bytes; {demo}.reu uses {used} bytes; "
              f"{image.name} with {(BUILD / f'{demo}.dat').stat().st_size} bytes of packed data")
        if args.check:
            print(f"  screenshot: {check(demo, prg, args.cycles, args.ntsc)}")


if __name__ == "__main__":
    main()
