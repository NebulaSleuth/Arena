#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 Michael Hartman

"""gen_arena - draw the arena game's artwork (needs Pillow).

  gen_arena.py OUTDIR

Writes, all drawn here from shapes and seeded noise (no outside assets):

  arena_back.png    512x512, the starfield and nebulae behind the arena
                    (15 colours, built from 8x8 stamps so its tiles repeat)
  arena_front.png   1024x1024, the arena: walls and rocks on transparent
                    16x16 cells (the world is 64x64 cells and wraps)
  arena_ship.png    five 32x32 frames side by side: the ship turned 0, 22.5,
                    45, 67.5 and 90 degrees clockwise from pointing up; the
                    other 11 headings are these flipped. The trim is blue,
                    which build.py turns into each player's colour
  arena_bullets.png four 8x8 bullets, one per player colour
  arena_boom.png    four 32x32 frames of an explosion
  arena.json        the map: "solid" (64 rows of 64 '0'/'1', a cell the
                    ships and bullets cannot pass) and "spawns" (pixel
                    centres of the 8 places a ship can start)

The outputs are committed (demos/art/), so building needs no Pillow.
"""
import json
import math
import random
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

CELL = 16
CELLS = 64
SCALE = 4                         # ships and rocks are drawn 4x, then reduced
PLAYER_HUES = (190, 55, 0, 120)   # cyan, yellow, red, green (VIC-II 3, 7, 10, 13)


def hsv(h, s, v, a=255):
    import colorsys
    r, g, b = colorsys.hsv_to_rgb((h % 360) / 360, s, v)
    return (round(r * 255), round(g * 255), round(b * 255), a)


def reduce(img, size):
    """Draw big, shrink, then make alpha hard (VIC-X has no partial alpha)."""
    small = img.resize(size, Image.LANCZOS)
    px = small.load()
    for y in range(size[1]):
        for x in range(size[0]):
            r, g, b, a = px[x, y]
            px[x, y] = (r, g, b, 255) if a >= 128 else (0, 0, 0, 0)
    return small


# --- the ship ------------------------------------------------------------
SHIP = {                          # outline points, ship pointing up, in a 32x32 frame
    "hull": [(16, 1.5), (19.5, 11), (21, 17), (29, 24), (29.5, 27.5), (21, 25.5), (19.5, 28.5),
             (12.5, 28.5), (11, 25.5), (2.5, 27.5), (3, 24), (11, 17), (12.5, 11)],
    "trim_l": [(11, 17), (3, 24), (2.5, 27.5), (6, 26.8), (11.5, 21)],
    "trim_r": [(21, 17), (29, 24), (29.5, 27.5), (26, 26.8), (20.5, 21)],
    "stripe": [(16, 4), (17.4, 10), (16, 19), (14.6, 10)],
    "canopy": [(16, 8.5), (18, 14), (16, 17.5), (14, 14)],
    "flame": [(13.5, 28.5), (18.5, 28.5), (16, 31.5)],
}


def ship_frame(angle):
    big = Image.new("RGBA", (32 * SCALE, 32 * SCALE), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    c, s = math.cos(math.radians(angle)), math.sin(math.radians(angle))

    def tr(points):
        out = []
        for (x, y) in points:
            x, y = x - 16, y - 16
            out.append(((16 + x * c - y * s) * SCALE, (16 + x * s + y * c) * SCALE))
        return out
    d.polygon(tr(SHIP["flame"]), fill=(255, 150, 40, 255))
    d.polygon(tr(SHIP["hull"]), fill=(150, 156, 170, 255), outline=(70, 74, 90, 255), width=SCALE)
    d.polygon(tr(SHIP["trim_l"]), fill=hsv(205, 0.85, 0.95))
    d.polygon(tr(SHIP["trim_r"]), fill=hsv(205, 0.85, 0.95))
    d.polygon(tr(SHIP["stripe"]), fill=hsv(205, 0.75, 0.75))
    d.polygon(tr(SHIP["canopy"]), fill=(30, 40, 70, 255), outline=(220, 235, 255, 255), width=SCALE // 2)
    # light from the top left: a highlight along the left half of the hull
    hl = Image.new("RGBA", big.size, (0, 0, 0, 0))
    ImageDraw.Draw(hl).polygon(tr([(16, 2.5), (12.8, 11.5), (11.6, 17), (15, 15)]), fill=(235, 240, 250, 150))
    big = Image.alpha_composite(big, hl)
    return reduce(big, (32, 32))


def ships():
    sheet = Image.new("RGBA", (160, 32), (0, 0, 0, 0))
    for k in range(5):
        sheet.paste(ship_frame(22.5 * k), (32 * k, 0))
    return sheet


def bullets():
    sheet = Image.new("RGBA", (32, 8), (0, 0, 0, 0))
    for k, h in enumerate(PLAYER_HUES):
        big = Image.new("RGBA", (8 * SCALE, 8 * SCALE), (0, 0, 0, 0))
        d = ImageDraw.Draw(big)
        m = 4 * SCALE
        d.ellipse([m - 3.6 * SCALE, m - 3.6 * SCALE, m + 3.6 * SCALE, m + 3.6 * SCALE], fill=hsv(h, 0.9, 0.7))
        d.ellipse([m - 2.4 * SCALE, m - 2.4 * SCALE, m + 2.4 * SCALE, m + 2.4 * SCALE], fill=hsv(h, 0.55, 1.0))
        d.ellipse([m - 1.1 * SCALE, m - 1.1 * SCALE, m + 1.1 * SCALE, m + 1.1 * SCALE], fill=(255, 255, 255, 255))
        sheet.paste(reduce(big, (8, 8)), (8 * k, 0))
    return sheet


def boom():
    rnd = random.Random(7)
    sheet = Image.new("RGBA", (128, 32), (0, 0, 0, 0))
    sparks = [(rnd.uniform(0, 2 * math.pi), rnd.uniform(0.5, 1.0)) for _ in range(14)]
    for k in range(4):
        big = Image.new("RGBA", (32 * SCALE, 32 * SCALE), (0, 0, 0, 0))
        d = ImageDraw.Draw(big)
        m = 16 * SCALE
        t = (k + 1) / 4
        r = (4 + 11 * t) * SCALE
        for (radius, colour) in ((r, (200, 40, 20, 255)), (r * 0.78, (255, 120, 30, 255)),
                                 (r * 0.5 * (1.2 - t), (255, 220, 110, 255)),
                                 (r * 0.25 * (1.2 - t), (255, 255, 230, 255))):
            if radius > SCALE:
                d.ellipse([m - radius, m - radius, m + radius, m + radius], fill=colour)
        if k == 3:                              # the last frame thins out: holes
            for _ in range(10):
                a, q = rnd.uniform(0, 2 * math.pi), rnd.uniform(0, r * 0.8)
                hr = rnd.uniform(2, 5) * SCALE
                x, y = m + q * math.cos(a), m + q * math.sin(a)
                d.ellipse([x - hr, y - hr, x + hr, y + hr], fill=(0, 0, 0, 0))
        for (a, sp) in sparks:
            q = (6 + 10 * t) * sp * SCALE
            x, y = m + q * math.cos(a), m + q * math.sin(a)
            d.ellipse([x - 1.2 * SCALE, y - 1.2 * SCALE, x + 1.2 * SCALE, y + 1.2 * SCALE],
                      fill=(255, 240, 160, 255))
        sheet.paste(reduce(big, (32, 32)), (32 * k, 0))
    return sheet


# --- the backdrop: 8x8 stamps, so the converter finds few distinct tiles ----
BACK_BG = (6, 7, 20)


def back():
    rnd = random.Random(11)
    w = 512
    img = Image.new("RGB", (w, w), BACK_BG)
    stars = []
    for k in range(14):                     # 8x8 star stamps
        s = Image.new("RGB", (8, 8), BACK_BG)
        d = ImageDraw.Draw(s)
        x, y = rnd.randrange(1, 7), rnd.randrange(1, 7)
        col = rnd.choice([(255, 255, 255), (190, 210, 255), (255, 235, 180), (150, 160, 200)])
        if k < 4:                           # a few bright ones with a cross
            d.point([(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)], fill=tuple(c // 2 for c in col))
        d.point((x, y), fill=col)
        stars.append(s)
    for ty in range(0, w, 8):
        for tx in range(0, w, 8):
            if rnd.random() < 0.16:
                img.paste(rnd.choice(stars), (tx, ty))
    # nebulae: soft clouds in 4 shades, drawn on the 8x8 grid
    shades = [(30, 14, 52), (52, 22, 84), (78, 34, 112), (110, 60, 150)]
    for (cx, cy, rx, ry, hue) in ((120, 140, 60, 40, 0), (380, 330, 70, 46, 1), (420, 90, 40, 30, 0),
                                  (150, 420, 46, 34, 1)):
        layer = Image.new("L", (w, w), 0)
        d = ImageDraw.Draw(layer)
        for _ in range(26):
            x = cx + rnd.gauss(0, rx * 0.45)
            y = cy + rnd.gauss(0, ry * 0.45)
            r = rnd.uniform(0.25, 0.55) * min(rx, ry)
            d.ellipse([x - r, y - r, x + r, y + r], fill=255)
        layer = layer.filter(ImageFilter.GaussianBlur(10))
        lp = layer.load()
        ip = img.load()
        pal = shades if hue == 0 else [(12, 30, 52), (20, 50, 84), (30, 76, 112), (60, 110, 150)]
        bayer = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
        for y in range(w):
            for x in range(w):
                v = lp[x, y]
                if v < 24:
                    continue
                level = (v - 24) / 231 * 4 + (bayer[y & 3][x & 3] - 7.5) / 16
                k = int(max(0, min(3, level)))
                if ip[x, y] == BACK_BG or k >= 2:
                    ip[x, y] = pal[k]
    return img.convert("RGBA")


# --- the arena: a 64x64 map of 16x16 cells ----------------------------------
def wall_tile():
    t = Image.new("RGBA", (CELL, CELL), (0, 0, 0, 0))
    d = ImageDraw.Draw(t)
    d.rectangle([0, 0, 15, 15], fill=(84, 92, 118, 255))
    d.line([(0, 0), (15, 0)], fill=(170, 180, 205, 255))
    d.line([(0, 0), (0, 15)], fill=(140, 150, 178, 255))
    d.line([(0, 15), (15, 15)], fill=(36, 40, 58, 255))
    d.line([(15, 0), (15, 15)], fill=(48, 52, 72, 255))
    d.rectangle([4, 4, 11, 11], fill=(66, 72, 96, 255))
    for (x, y) in ((2, 2), (13, 2), (2, 13), (13, 13)):
        d.point((x, y), fill=(200, 205, 220, 255))
    d.line([(5, 10), (10, 5)], fill=(255, 190, 60, 255))
    return t


def rock(size, seed):
    rnd = random.Random(seed)
    n = size * SCALE
    big = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(big)
    pts = []
    for k in range(11):
        a = 2 * math.pi * k / 11
        r = n * 0.47 * rnd.uniform(0.78, 1.0)
        pts.append((n / 2 + r * math.cos(a), n / 2 + r * math.sin(a)))
    d.polygon(pts, fill=(112, 88, 70, 255))
    inner = [(n / 2 + (x - n / 2) * 0.8 - n * 0.05, n / 2 + (y - n / 2) * 0.8 - n * 0.05) for (x, y) in pts]
    d.polygon(inner, fill=(140, 112, 88, 255))
    hi = [(n / 2 + (x - n / 2) * 0.45 - n * 0.12, n / 2 + (y - n / 2) * 0.45 - n * 0.12) for (x, y) in pts]
    d.polygon(hi, fill=(176, 146, 116, 255))
    for _ in range(size // 6 + 2):              # craters
        x, y = rnd.uniform(n * 0.3, n * 0.7), rnd.uniform(n * 0.3, n * 0.7)
        r = rnd.uniform(0.06, 0.11) * n
        d.ellipse([x - r, y - r, x + r, y + r], fill=(86, 66, 52, 255))
        d.arc([x - r, y - r, x + r, y + r], 200, 380, fill=(190, 160, 130, 255), width=SCALE)
    return reduce(big, (size, size))


def arena():
    rnd = random.Random(2026)
    solid = [[0] * CELLS for _ in range(CELLS)]
    kind = [[None] * CELLS for _ in range(CELLS)]
    # spawn points: a 4x2 grid with some jitter; their surroundings stay clear
    spawns = []
    for j in range(2):
        for i in range(4):
            spawns.append((i * 16 + 8 + rnd.randint(-2, 2), j * 32 + 16 + rnd.randint(-3, 3)))
    keep = set()
    for (sx, sy) in spawns:
        for dy in range(-3, 4):
            for dx in range(-3, 4):
                keep.add(((sx + dx) % CELLS, (sy + dy) % CELLS))

    def put(x, y, k):
        x, y = x % CELLS, y % CELLS
        if (x, y) in keep or kind[y][x] is not None:
            return False
        kind[y][x] = k
        solid[y][x] = 1
        return True
    # four forts: square rings with a gap in each side
    for (fx, fy) in ((4, 4), (36, 6), (12, 40), (44, 38)):
        for k in range(10):
            if k not in (4, 5):
                put(fx + k, fy, "wall")
                put(fx + k, fy + 9, "wall")
                put(fx, fy + k, "wall")
                put(fx + 9, fy + k, "wall")
    for _ in range(16):                          # wall segments
        x, y = rnd.randrange(CELLS), rnd.randrange(CELLS)
        n = rnd.randint(4, 9)
        horiz = rnd.random() < 0.5
        for k in range(n):
            put(x + k if horiz else x, y if horiz else y + k, "wall")
    big_rocks = []
    for _ in range(14):                          # 2x2 rocks
        x, y = rnd.randrange(CELLS), rnd.randrange(CELLS)
        cells = [((x + dx) % CELLS, (y + dy) % CELLS) for dy in (0, 1) for dx in (0, 1)]
        if all(c not in keep and kind[c[1]][c[0]] is None for c in cells):
            for (cx, cy) in cells:
                put(cx, cy, "bigrock")
            big_rocks.append((x, y, rnd.randrange(3)))
    for _ in range(30):                          # small rocks
        put(rnd.randrange(CELLS), rnd.randrange(CELLS), ("rock", rnd.randrange(3)))

    img = Image.new("RGBA", (CELLS * CELL, CELLS * CELL), (0, 0, 0, 0))
    wt = wall_tile()
    small = [rock(16, 100 + k) for k in range(3)]
    large = [rock(32, 200 + k) for k in range(3)]
    for y in range(CELLS):
        for x in range(CELLS):
            k = kind[y][x]
            if k == "wall":
                img.alpha_composite(wt, (x * CELL, y * CELL))
            elif isinstance(k, tuple):
                img.alpha_composite(small[k[1]], (x * CELL, y * CELL))
    for (x, y, v) in big_rocks:                  # 32x32, may cross the wrap: in 4 parts
        for (dx, dy) in ((0, 0), (1, 0), (0, 1), (1, 1)):
            part = large[v].crop((dx * 16, dy * 16, dx * 16 + 16, dy * 16 + 16))
            img.alpha_composite(part, (((x + dx) % CELLS) * CELL, ((y + dy) % CELLS) * CELL))
    info = {"solid": ["".join(str(v) for v in row) for row in solid],
            "spawns": [[sx * CELL + CELL // 2, sy * CELL + CELL // 2] for (sx, sy) in spawns]}
    return img, info


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    out.mkdir(parents=True, exist_ok=True)
    ships().save(out / "arena_ship.png")
    bullets().save(out / "arena_bullets.png")
    boom().save(out / "arena_boom.png")
    back().save(out / "arena_back.png")
    img, info = arena()
    img.save(out / "arena_front.png")
    (out / "arena.json").write_text(json.dumps(info, indent=1) + "\n", newline="\n")
    print(f"arena art in {out}")


if __name__ == "__main__":
    main()
