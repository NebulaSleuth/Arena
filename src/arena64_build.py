#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""Build the arena for a stock C64 (arena64.s, VIC-II only), and the disk
that holds both versions behind one launcher.

  python arena64_build.py            build/arena64/arena64.prg
  python arena64_build.py --disk     also build/arena-both.d64: ARENA (the
                                     launcher), ARENA-X, ARENA-X.DAT, ARENA-64

The game is arena_core.inc, the same as the VIC-X build (arena.s), so the
two play one game and agree on every checksum. The art is the VIC-X art
made smaller: the arena's 16x16 cells become 2x2 multicolour characters in
four colours, the ships 16 multicolour sprites (every heading drawn; the
VIC-II cannot flip), the explosions four hi-res sprites.

VICX_DEMO_DEFS (NET, REPLAY, AUTOPLAY, SEED=...) and ARENA_RELAY,
ARENA_REPLAY, ARENA_SLOT work as for build.py arena. --disk needs
build.py arena run first (it takes ARENA-X from build/arena.prg).
"""
import argparse
import colorsys
import json
import os
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import build as B  # noqa: E402

OUT = B.BUILD / "arena64"
# the VIC-II palette (Pepto), for matching the art's colours
C64 = np.array([(0, 0, 0), (255, 255, 255), (104, 55, 43), (112, 164, 178), (111, 61, 134), (88, 141, 67),
                (53, 40, 121), (184, 199, 111), (111, 79, 37), (67, 57, 0), (154, 103, 89), (68, 68, 68),
                (108, 108, 108), (154, 210, 132), (108, 94, 181), (149, 149, 149)], float)
MC = (0, 11, 12, 7)          # characters: background, $D022, $D023, colour RAM (the best fit, yellow for 3)
SPR_MC = (15, 11)            # ships: $D025 light grey, $D026 dark grey; the trim in the player's colour
BULLET_CH = 240              # 16 bullet characters: 2x2 pixels at 4 x 4 places in a cell
FIRST_CH = 0x40              # the arena's characters from here; below, blank


def mc_bytes(rows):
    """Rows of 4 two-bit pixels -> bytes."""
    return bytes((r[0] << 6) | (r[1] << 4) | (r[2] << 2) | r[3] for r in rows)


def arena_chars():
    """The arena's 64x64 cells as types of 2x2 characters: the charset, a
    map of types and four tables (top-left, top-right, bottom-left,
    bottom-right character of each type)."""
    im = np.asarray(Image.open(B.ART / "arena_front.png").convert("RGBA")).astype(float)
    fat = (im[:, 0::2] + im[:, 1::2]) / 2                    # 1024 x 512: multicolour pixels
    rgb, alpha = fat[..., :3], fat[..., 3]
    pal = C64[list(MC)]
    d = ((rgb[..., None, :] - pal[None, None, :, :]) ** 2).sum(-1)
    idx = d.argmin(-1)
    idx[alpha <= 128] = 0
    types, order, tmap = {}, {}, bytearray()
    for cy in range(64):
        for cx in range(64):
            cell = idx[cy * 16:(cy + 1) * 16, cx * 8:(cx + 1) * 8].copy()
            if not cell.any():                              # empty: now and then a star
                h = (cx * 7919 + cy * 104729) * 2654435761 & 0xFFFFFFFF
                if h % 7 < 2:
                    cell[(h >> 8) % 16, (h >> 12) % 8] = 3 if h % 7 == 0 else 2
            key = cell.tobytes()
            if key not in order:
                order[key] = len(types)
                types[key] = cell
            tmap.append(order[key])
    if len(types) > 256:
        raise SystemExit(f"arena64: {len(types)} cell types, at most 256")
    # codes $00-$3F stay blank: the score line's last pixel row is drawn with
    # this set (the interrupt switches late in that line), and its spaces,
    # digits and letters are codes below $40
    chars, cset = {bytes(8): 0}, [bytes(8)] * FIRST_CH
    tabs = [bytearray(256) for _ in range(4)]
    for t, cell in enumerate(types.values()):
        for q, (y0, x0) in enumerate(((0, 0), (0, 4), (8, 0), (8, 4))):
            ch = mc_bytes(cell[y0:y0 + 8, x0:x0 + 4].tolist())
            if ch not in chars:
                chars[ch] = len(cset)
                cset.append(ch)
            tabs[q][t] = chars[ch]
    if len(cset) > BULLET_CH:
        raise SystemExit(f"arena64: {len(cset) - FIRST_CH} characters, at most {BULLET_CH - FIRST_CH}")
    cset += [bytes(8)] * (BULLET_CH - len(cset))
    for sy in range(4):                                     # the bullets: colour 3, 2x2 pixels
        for sx in range(4):
            rows = [[0] * 4 for _ in range(8)]
            rows[sy * 2][sx] = rows[sy * 2 + 1][sx] = 3
            cset.append(mc_bytes(rows))
    return b"".join(cset), bytes(tmap), b"".join(tabs), len(types), len(chars) - 1


def sprite_frames():
    """16 ship headings (multicolour), 4 explosion frames and 8 opponent
    arrows (hi-res), 64 bytes each. Heading h is frame f of arena_ship.png flipped as
    build.arena_tables says (0-4 as drawn, then flips)."""
    ship = Image.open(B.ART / "arena_ship.png").convert("RGBA")
    out = bytearray()
    for h in range(16):
        if h <= 4:
            f, fx, fy = h, False, False
        elif h <= 8:
            f, fx, fy = 8 - h, False, True
        elif h <= 12:
            f, fx, fy = h - 8, True, True
        else:
            f, fx, fy = 16 - h, True, False
        im = ship.crop((f * 32, 0, f * 32 + 32, 32))
        if fx:
            im = im.transpose(Image.FLIP_LEFT_RIGHT)
        if fy:
            im = im.transpose(Image.FLIP_TOP_BOTTOM)
        a = np.asarray(im).astype(float)
        rows = []
        for y in range(21):
            row = []
            for x in range(12):
                blk = a[int(y * 32 / 21):max(int((y + 1) * 32 / 21), int(y * 32 / 21) + 1),
                        int(x * 32 / 12):max(int((x + 1) * 32 / 12), int(x * 32 / 12) + 1)]
                op = blk[..., 3] > 128
                if op.mean() < 0.4:
                    row.append(0)
                    continue
                r, g, b = blk[op][:, :3].mean(0) / 255
                hh, s, v = colorsys.rgb_to_hsv(r, g, b)
                if s > 0.3 and 0.47 <= hh <= 0.67:
                    row.append(2)                           # the trim: the sprite's own colour
                elif v > 0.45:
                    row.append(1)                           # $D025
                else:
                    row.append(3)                           # $D026
            rows.append(row)
        for row in rows:
            for k in range(3):
                p = row[k * 4:k * 4 + 4]
                out.append((p[0] << 6) | (p[1] << 4) | (p[2] << 2) | p[3])
        out.append(0)
    boom = Image.open(B.ART / "arena_boom.png").convert("RGBA")
    for f in range(4):
        a = np.asarray(boom.crop((f * 32, 0, f * 32 + 32, 32)).resize((24, 21), Image.BOX)).astype(float)
        bits = (a[..., 3] > 100) & (a[..., :3].max(-1) > 90)
        for y in range(21):
            for k in range(3):
                v = 0
                for x in range(8):
                    v = (v << 1) | int(bits[y, k * 8 + x])
                out.append(v)
        out.append(0)
    for rows in B.arena_arrows():       # 8 arrows (hi-res), 16x16 centred in 24x21
        for y in range(21):
            v = rows[y - 2] << 4 if 2 <= y < 18 else 0
            out += bytes((v >> 16, (v >> 8) & 255, v & 255))
        out.append(0)
    return bytes(out)


def make(defs):
    OUT.mkdir(parents=True, exist_ok=True)
    cset, tmap, tabs, ntypes, nchars = arena_chars()
    (OUT / "chars.bin").write_bytes(cset)
    (OUT / "map.bin").write_bytes(tmap)
    (OUT / "cells.bin").write_bytes(tabs)
    (OUT / "sprites.bin").write_bytes(sprite_frames())
    info = json.loads((B.ART / "arena.json").read_text())
    (OUT / "solid.bin").write_bytes(bytes(int(c) for row in info["solid"] for c in row))
    if "REPLAY" in defs:
        (OUT / "replay.bin").write_bytes(B.arena_replay())
    B.arena_tables(OUT / "tables.inc")
    host, port = os.environ.get("ARENA_RELAY", "192.168.1.181:6465").rsplit(":", 1)
    (OUT / "arena64.inc").write_text("\n".join([
        "; arena64.inc - generated by arena64_build.py",
        f'.define RELAY_HOST "{host}"', f"RELAY_PORT = {int(port)}", *B.arena_player(),
        f"COL_BG = {MC[0]}", f"COL_D022 = {MC[1]}", f"COL_D023 = {MC[2]}", f"COL_CRAM = {MC[3]}",
        f"COL_SPR1 = {SPR_MC[0]}", f"COL_SPR2 = {SPR_MC[1]}", f"BULLET_CH = {BULLET_CH}", ""]), newline="\n")
    print(f"arena64: {ntypes} cell types, {nchars} characters")


def assemble(defs):
    obj, prg = OUT / "arena64.o", OUT / "arena64.prg"
    d = [x for v in defs for x in ("-D", v)]
    B.run([Path(B.CC65) / "ca65", "-g", *d, "-I", B.REPO / "include", "-I", HERE / "lib", "-I", OUT,
           "--bin-include-dir", OUT, "-o", obj, HERE / "arena64.s"])
    B.run([Path(B.CC65) / "ld65", "-C", HERE / "lib" / "arena64.cfg", "-Ln", OUT / "arena64.lbl", "-o", prg, obj])
    return prg


def disk(prg64):
    """build/arena-both.d64: ARENA (the launcher, first so LOAD"*",8 finds it),
    ARENA-X and its ARENA.DAT (build.py arena, with the same VICX_DEMO_DEFS),
    ARENA-64."""
    B.run([sys.executable, HERE / "build.py", "arena"])
    obj, boot = OUT / "arena_boot.o", OUT / "arena_boot.prg"
    B.run([Path(B.CC65) / "ca65", "-I", B.REPO / "include", "-o", obj, HERE / "arena_boot.s"])
    B.run([Path(B.CC65) / "ld65", "-C", HERE / "lib" / "demo.cfg", "-o", boot, obj])
    image = B.BUILD / "arena-both.d64"
    B.d64write.write(image, "ARENA", "VX", [
        ("ARENA", "prg", boot.read_bytes(), 10),
        ("ARENA-X", "prg", (B.BUILD / "arena.prg").read_bytes(), 10),
        ("ARENA.DAT", "seq", (B.BUILD / "arena.dat").read_bytes(), "122ms"),
        ("ARENA-64", "prg", prg64.read_bytes(), 10)])
    return image


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--disk", action="store_true", help="also the two-version disk with the launcher")
    a = ap.parse_args()
    defs = os.environ.get("VICX_DEMO_DEFS", "").split()
    make(defs)
    prg = assemble(defs)
    print(f"arena64: {prg.name}, {prg.stat().st_size} bytes")
    if a.disk:
        print(f"arena64: {disk(prg)}")


if __name__ == "__main__":
    main()
