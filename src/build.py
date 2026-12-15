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

The shared steps (packing, assembling, the disk, the MiSTer launcher, the
headless check) and the start-up and loader code are the vicx-kit, the kit/
submodule (README.md).
"""

import argparse
import json
import math
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parent
sys.path.insert(0, str(REPO / "kit"))
from vicxkit import build as K  # noqa: E402

BUILD = HERE / "build"
ART = HERE / "art"                  # prepared artwork (committed)
HW = "v2"                           # the VIC-X version: kit/hw/v2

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
    host, port = os.environ.get("ARENA_RELAY", "arena.nebulasleuth.com:6465").rsplit(":", 1)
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


def make_assets():
    for name, folder, args in CONVERSIONS:
        K.run([sys.executable, K.PNG2VICX, folder / f"{name}.png", "-o", BUILD / name] + args)


def build(demo):
    """The REU image, data file and assets.inc (the kit's pack: the largest
    packed block as DATA_MAX_PACKED, for arena.s's LD_IN_FIT), tables.inc,
    the PRG, the disk and the MiSTer launcher."""
    used = K.pack(demo, DEMOS[demo], BUILD, dirs=(BUILD, ART), lines=arena_files(),
                  packmax_sym="DATA_MAX_PACKED")
    arena_tables(BUILD / demo / "tables.inc")
    prg = K.assemble(HERE / f"{demo}.s", BUILD / f"{demo}.prg", HW, include=(HERE / "lib", BUILD / demo))
    image = K.disk(demo, prg, BUILD)
    K.mgl(demo, BUILD)
    return used, prg, image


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
        used, prg, image = build(demo)
        print(f"{demo}: {prg.name}, {prg.stat().st_size} bytes; {demo}.reu uses {used} bytes; "
              f"{image.name} with {(BUILD / f'{demo}.dat').stat().st_size} bytes of packed data")
        if args.check:
            print(f"  screenshot: {K.check(demo, prg, BUILD, args.cycles, args.ntsc)}")


if __name__ == "__main__":
    main()
