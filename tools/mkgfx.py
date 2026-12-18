# Generate the Game Boy graphics: logo, font, sprites and one tile set per scene.
# usage: mkgfx.py logo.png out_dir   -> out_dir/gfx_const.inc, out_dir/gfx_data.inc
#
# Tiles hold colour indices: 0 = background (black, and the only index sprites
# with the "behind BG" flag show through), 1 = dark, 2 = light, 3 = brightest.
# The normal palette (BGP $1B) shows index i as shade 3 - i; scenes change
# BGP per scanline for gradients and flashes.
#
# VRAM (see main.s): block 0 $8000 = black + logo (BG with LCDC.4 = 1, logo lines)
#                    block 1 $8800 = font, sprites, then scene tiles (ids 128-255)
#                    block 2 $9000 = black + scene tiles (ids 1-127, LCDC.4 = 0)
# SPDX-License-Identifier: GPL-2.0-or-later
import sys, zlib, struct, math

def read_png(path):
    d = open(path, "rb").read()
    assert d[:8] == b"\x89PNG\r\n\x1a\n", "not a PNG"
    pos, idat, pal, trns = 8, b"", None, None
    while pos < len(d):
        n, t = struct.unpack(">I4s", d[pos:pos+8]); body = d[pos+8:pos+8+n]; pos += 12 + n
        if t == b"IHDR": w, h, bd, ct, _, _, il = struct.unpack(">IIBBBBB", body)
        elif t == b"PLTE": pal = [tuple(body[i:i+3]) for i in range(0, len(body), 3)]
        elif t == b"tRNS": trns = body
        elif t == b"IDAT": idat += body
    if not (bd == 8 and ct in (0, 2, 3, 4, 6) and il == 0):
        sys.exit(f"mkgfx: {path}: need an 8-bit, non-interlaced PNG (got bit depth {bd}, colour type {ct})")
    bpp = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ct]
    raw, stride, rows, prev, p = zlib.decompress(idat), w * bpp, [], bytearray(w * bpp), 0
    for y in range(h):
        f = raw[p]; line = bytearray(raw[p+1:p+1+stride]); p += 1 + stride
        for i in range(stride):
            a = line[i-bpp] if i >= bpp else 0; b = prev[i]; c = prev[i-bpp] if i >= bpp else 0
            if f == 1: line[i] = (line[i] + a) & 255
            elif f == 2: line[i] = (line[i] + b) & 255
            elif f == 3: line[i] = (line[i] + (a + b) // 2) & 255
            elif f == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2*c)
                line[i] = (line[i] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        row = []
        for x in range(w):
            q = line[x*bpp:x*bpp+bpp]
            if ct == 0: row.append((q[0], q[0], q[0], 255))
            elif ct == 4: row.append((q[0], q[0], q[0], q[1]))
            elif ct == 2: row.append((q[0], q[1], q[2], 255))
            elif ct == 3: row.append(pal[q[0]] + ((trns[q[0]] if trns and q[0] < len(trns) else 255),))
            else: row.append(tuple(q))
        rows.append(row)
        prev = line
    return w, h, rows

def lum(px):  # 0..1, transparent = black
    r, g, b, a = px
    return (0.299 * r + 0.587 * g + 0.114 * b) * a / (255 * 255)

def encode(tile):  # 8x8 colour indices -> 16 bytes 2bpp
    out = []
    for row in tile:
        lo = hi = 0
        for x, c in enumerate(row):
            lo |= (c & 1) << (7 - x); hi |= (c >> 1) << (7 - x)
        out += [lo, hi]
    return bytes(out)

def blank(c=0):
    return [[c] * 8 for _ in range(8)]

BLACK = encode(blank())

class Tiles:
    """Tiles at given ids; add() de-duplicates, block() keeps a run of ids contiguous."""
    def __init__(self, ids):
        self.free, self.data = list(ids), {}
        self.known = {BLACK: 0}
    def add(self, tile):
        b = encode(tile)
        if b not in self.known:
            if not self.free: sys.exit("mkgfx: out of tile ids")
            i = self.free.pop(0); self.known[b] = i; self.data[i] = b
        return self.known[b]
    def block(self, tiles):
        n = len(tiles)
        for k in range(len(self.free) - n + 1):
            run = self.free[k:k+n]
            if run[-1] - run[0] == n - 1:
                for i, t in zip(run, tiles): self.data[i] = encode(t)
                del self.free[k:k+n]
                return run[0]
        sys.exit(f"mkgfx: no room for {n} contiguous tiles")
    def runs(self):
        """[(first id, [tile bytes...]), ...] for contiguous ids"""
        out = []
        for i in sorted(self.data):
            if out and out[-1][0] + len(out[-1][1]) == i: out[-1][1].append(self.data[i])
            else: out.append((i, [self.data[i]]))
        return out

# ---------------------------------------------------------------- logo
w, h, px = read_png(sys.argv[1])
MAXW, MAXH = 160, 56
if w > MAXW or h > MAXH:                 # big logo: box-filter it down to fit
    f = max(w / MAXW, h / MAXH)
    ow, oh = max(1, int(w / f)), max(1, int(h / f))
    img = []
    for oy in range(oh):
        y0, y1 = int(oy * h / oh), max(int(oy * h / oh) + 1, int((oy + 1) * h / oh))
        row = []
        for ox in range(ow):
            x0, x1 = int(ox * w / ow), max(int(ox * w / ow) + 1, int((ox + 1) * w / ow))
            s = [lum(px[y][x]) for y in range(y0, y1) for x in range(x0, x1)]
            row.append(sum(s) / len(s))
        img.append(row)
    how = f"scaled down 1/{f:.2f}"
else:
    scale = max(1, min(MAXW // w, MAXH // h))
    ow, oh = w * scale, h * scale
    img = [[lum(px[y // scale][x // scale]) for x in range(ow)] for y in range(oh)]
    how = f"x{scale}"
top = max(max(r) for r in img) or 1.0
lw, lh = -(-ow // 8), -(-oh // 8)
ox, oy = (lw * 8 - ow) // 2, (lh * 8 - oh) // 2
canvas = [[0] * (lw * 8) for _ in range(lh * 8)]
for y in range(oh):
    for x in range(ow):
        canvas[oy + y][ox + x] = min(3, round(img[y][x] / top * 3))
logo = Tiles(range(1, 128))
logo_map = [logo.add([row[tx*8:tx*8+8] for row in canvas[ty*8:ty*8+8]]) for ty in range(lh) for tx in range(lw)]
logo_n = len(logo.data)

# ---------------------------------------------------------------- common: font + sprites (block 1)
FONT = {
 "A":"01110 10001 10001 11111 10001 10001 10001", "B":"11110 10001 10001 11110 10001 10001 11110",
 "C":"01110 10001 10000 10000 10000 10001 01110", "D":"11110 10001 10001 10001 10001 10001 11110",
 "E":"11111 10000 10000 11110 10000 10000 11111", "F":"11111 10000 10000 11110 10000 10000 10000",
 "G":"01110 10001 10000 10111 10001 10001 01111", "H":"10001 10001 10001 11111 10001 10001 10001",
 "I":"01110 00100 00100 00100 00100 00100 01110", "J":"00111 00010 00010 00010 00010 10010 01100",
 "K":"10001 10010 10100 11000 10100 10010 10001", "L":"10000 10000 10000 10000 10000 10000 11111",
 "M":"10001 11011 10101 10101 10001 10001 10001", "N":"10001 10001 11001 10101 10011 10001 10001",
 "O":"01110 10001 10001 10001 10001 10001 01110", "P":"11110 10001 10001 11110 10000 10000 10000",
 "Q":"01110 10001 10001 10001 10101 10010 01101", "R":"11110 10001 10001 11110 10100 10010 10001",
 "S":"01111 10000 10000 01110 00001 00001 11110", "T":"11111 00100 00100 00100 00100 00100 00100",
 "U":"10001 10001 10001 10001 10001 10001 01110", "V":"10001 10001 10001 10001 10001 01010 00100",
 "W":"10001 10001 10001 10101 10101 10101 01010", "X":"10001 10001 01010 00100 01010 10001 10001",
 "Y":"10001 10001 10001 01010 00100 00100 00100", "Z":"11111 00001 00010 00100 01000 10000 11111",
 "0":"01110 10001 10011 10101 11001 10001 01110", "1":"00100 01100 00100 00100 00100 00100 01110",
 "2":"01110 10001 00001 00010 00100 01000 11111", "3":"11111 00010 00100 00010 00001 10001 01110",
 "4":"00010 00110 01010 10010 11111 00010 00010", "5":"11111 10000 11110 00001 00001 10001 01110",
 "6":"00110 01000 10000 11110 10001 10001 01110", "7":"11111 00001 00010 00100 01000 01000 01000",
 "8":"01110 10001 10001 01110 10001 10001 01110", "9":"01110 10001 10001 01111 00001 00010 01100",
 "/":"00001 00010 00010 00100 01000 01000 10000", "-":"00000 00000 00000 11111 00000 00000 00000",
 "x":"00000 00000 10001 01010 00100 01010 10001", "!":"00100 00100 00100 00100 00100 00000 00100",
 ".":"00000 00000 00000 00000 00000 00000 00100", ",":"00000 00000 00000 00000 00000 00100 01000",
 "'":"00100 00100 01000 00000 00000 00000 00000", ":":"00000 00100 00000 00000 00000 00100 00000",
 "?":"01110 10001 00001 00010 00100 00000 00100", "(":"00010 00100 01000 01000 01000 00100 00010",
 ")":"01000 00100 00010 00010 00010 00100 01000", "+":"00000 00100 00100 11111 00100 00100 00000",
 "*":"00000 10101 01110 11111 01110 10101 00000", "&":"01100 10010 10100 01000 10101 10010 01101",
 "#":"01010 01010 11111 01010 11111 01010 01010", "=":"00000 00000 11111 00000 11111 00000 00000",
 "@":"00000 01010 11111 11111 01110 00100 00000",   # a heart
}
def glyph(ch, wide=False):
    rows = FONT[ch].split()
    if not wide:
        g = blank()
        for y, bits in enumerate(rows):
            for x, bit in enumerate(bits):
                if bit == "1": g[y][x + 1] = 3
        return [g]
    l, r = blank(), blank()       # 10x7, pixels doubled horizontally, centred in 16x8
    for y, bits in enumerate(rows):
        for x, bit in enumerate(bits):
            if bit == "1":
                for k in (2 * x + 3, 2 * x + 4):
                    (l if k < 8 else r)[y][k % 8] = 3
    return [l, r]

common = Tiles(range(128, 256))
FONT_FIRST = common.block([glyph(c)[0] for c in FONT])
charmap = {" ": 0}
for k, c in enumerate(FONT): charmap[c] = FONT_FIRST + k

def spr(points):
    t = blank()
    for x, y, c in points: t[y][x] = c
    return t
SPR_STAR = common.block([
    spr([(3, 3, 1)]),                                        # far: dark dot
    spr([(3, 3, 2)]),                                        # mid: light dot
    spr([(3, 3, 3), (4, 3, 2)]),                             # near: bright + trail
    spr([(3, 3, 3), (4, 3, 2), (5, 3, 1)]),                  # fast: streak
    spr([(3, 2, 2), (2, 3, 2), (3, 3, 3), (4, 3, 2), (3, 4, 2)]),  # sparkle
])
SCENE_IDS = list(range(1, 128)) + common.free[:]   # what each scene may use

# ---------------------------------------------------------------- scene tile sets
scenes = {}

# CLASSIC: scrolling waveform (two 4 px columns per tile, 0-8 px in 2 px steps) + LED segments
s = Tiles(SCENE_IDS)
def wave_tile(f0, f1, up):
    t = blank()
    for half, f in ((0, f0), (1, f1)):
        fill = f * 2
        for k in range(fill):
            y = 7 - k if up else k
            c = 3 if (k == fill - 1 and fill < 8) else 2   # bright edge on the outline
            for x in range(4): t[y][half * 4 + x] = c
    return t
def seg(c):
    t = blank()
    for y in range(1, 7):
        for x in range(1, 7): t[y][x] = c
    return t
consts = {}
consts["WAVE_UP"] = s.block([wave_tile(a, b, True) for a in range(5) for b in range(5)])
consts["WAVE_DN"] = s.block([wave_tile(a, b, False) for a in range(5) for b in range(5)])
consts["SEG_OFF"] = s.block([seg(1), seg(2), seg(3)])
consts["SEG_PEAK"] = consts["SEG_OFF"] + 1
consts["SEG_ON"] = consts["SEG_OFF"] + 2
scenes["classic"] = s

# SCOPE: the upper half of a big waveform as a polyline, 1 px resolution. Tile (a, b):
# the line enters at height a (left edge) and leaves at b (right edge), heights in
# pixels above the tile's bottom, -1..8 (clamped). Below the line: dark vertical
# lines on every other column, like samples.
s = Tiles(SCENE_IDS)
def seg_tile(a, b):
    t = blank()
    for x in range(8):
        h0 = a + (b - a) * x / 8; h1 = a + (b - a) * (x + 1) / 8
        lo, hi = min(h0, h1), max(h0, h1)
        mid = (h0 + h1) / 2
        line = set(range(math.floor(lo), max(math.floor(lo) + 1, math.ceil(hi))))
        line.add(math.floor(mid))
        for k in range(8):                 # k = height above the tile bottom
            y = 7 - k
            if k in line: t[y][x] = 3
            elif k < mid and x % 2 == 0: t[y][x] = 1   # fill: sample lines
    return t
consts["SCOPE_SEG"] = s.block([seg_tile(a, b) for a in range(-1, 9) for b in range(-1, 9)])
def square(level):
    t = blank()
    for y in range(7):
        for x in range(7):
            edge = x in (0, 6) or y in (0, 6)
            t[y][x] = level if level else (1 if edge else 0)
    return t
consts["SCOPE_SQ"] = s.block([square(i) for i in range(4)])
scenes["scope"] = s

# SPECTRUM: bar tiles, fill f = 0..8 px from the bottom, peak line at row p (-1 = none)
s = Tiles(SCENE_IDS)
def bar_tile(f, p):
    t = blank()
    for k in range(8):
        y = 7 - k
        for x in range(1, 7):
            if k < f: t[y][x] = 3
            elif k == p: t[y][x] = 2
    return t
consts["BAR"] = s.block([bar_tile(f, p) for f in range(9) for p in range(-1, 8)])
scenes["spectrum"] = s

# SUNSET: sun over a perspective grid. Map rows 9-17 (screen lines 72-143),
# horizon at line 112 (map row 14), vanishing point x = 80.
s = Tiles(SCENE_IDS)
HOR, VX, R = 112, 80, 30
img = [[0] * 256 for _ in range(72)]          # map pixel rows 72..143
for y in range(72, HOR):
    for x in range(256):
        if (x + 0.5 - VX) ** 2 + (y + 0.5 - HOR) ** 2 <= R * R: img[y - 72][x] = 3
for k in range(-12, 13):                        # floor lines, 22 px apart at the bottom
    xb = VX + k * 22
    for y in range(HOR, 144):
        d = (y + 1 - HOR) / (144 - HOR)
        x0 = VX + (xb - VX) * (y - HOR) / (144 - HOR); x1 = VX + (xb - VX) * (y + 1 - HOR) / (144 - HOR)
        for x in range(math.floor(min(x0, x1)), math.floor(max(x0, x1)) + 1):
            img[y - 72][x % 256] = 2
sun_map = []
for ty in range(9):
    for tx in range(32):
        col = tx if tx < 24 else tx - 32       # map columns -8..23: keep -2..21
        if ty >= 5 and not -2 <= col <= 21: sun_map.append(0); continue
        if ty < 5 and not 0 <= col <= 19: sun_map.append(0); continue
        sun_map.append(s.add([img[ty*8 + y][(col * 8 + x) % 256] for x in range(8)] for y in range(8)))
scenes["sunset"] = s

# CRACKTRO: a double-width font for the big scroller (2 tiles per character)
s = Tiles(SCENE_IDS)
consts["WIDE_FONT"] = s.block([t for c in FONT for t in glyph(c, wide=True)])
scenes["crack"] = s

# ---------------------------------------------------------------- output
out = sys.argv[2]
with open(f"{out}/gfx_const.inc", "w") as f:
    f.write("; generated by tools/mkgfx.py - do not edit\n")
    f.write(f"DEF LOGO_W EQU {lw}\nDEF LOGO_H EQU {lh}\nDEF LOGO_PX_W EQU {ow}\n")
    f.write(f"DEF FONT_FIRST EQU {FONT_FIRST}\nDEF FONT_COUNT EQU {len(FONT)}\nDEF FONT_0 EQU {charmap['0']}\n")
    f.write(f"DEF SPR_STAR EQU {SPR_STAR}\nDEF SCENE_FREE1 EQU {SCENE_IDS[127]}\n")
    for k, v in consts.items():
        f.write(f"DEF {k} EQU {v}\n")
    for ch, i in charmap.items():
        q = '\\"' if ch == '"' else ch
        f.write(f'CHARMAP "{q}", {i}\n')
    for c in "abcdefghijklmnopqrstuvwyz":
        f.write(f'CHARMAP "{c}", {charmap[c.upper()]}\n')

def tileset(f, label, t):
    f.write(f"{label}::\n")
    for first, tiles in t.runs():
        f.write(f"    db {len(tiles)}\n    dw ${(0x9000 if first < 128 else 0x8000) + first * 16:04X}\n")
        for b in tiles:
            f.write("    db " + ",".join(f"${x:02X}" for x in b) + "\n")
    f.write("    db 0\n")

with open(f"{out}/gfx_data.inc", "w") as f:
    f.write("; generated by tools/mkgfx.py - do not edit\n")
    f.write("; tile sets: runs of (count, VRAM address, tiles), ended by count 0\n")
    f.write('SECTION "gfx_data", ROMX\n')
    f.write("GfxCommon::\n    db 1\n    dw $8000\n    db " + ",".join("$00" for _ in range(16)) + "\n")
    f.write("    db 1\n    dw $9000\n    db " + ",".join("$00" for _ in range(16)) + "\n")
    for first, tiles in logo.runs() + common.runs():
        f.write(f"    db {len(tiles)}\n    dw ${0x8000 + first * 16:04X}\n")
        for b in tiles:
            f.write("    db " + ",".join(f"${x:02X}" for x in b) + "\n")
    f.write("    db 0\n")
    for name, t in scenes.items():
        tileset(f, "Gfx" + name.capitalize(), t)
    f.write("LogoMap::\n")
    for r in range(lh):
        f.write("    db " + ",".join(f"${i:02X}" for i in logo_map[r*lw:(r+1)*lw]) + "\n")
    f.write("SunsetMap::                 ; map rows 9-17, 32 columns\n")
    for r in range(9):
        f.write("    db " + ",".join(f"${i:02X}" for i in sun_map[r*32:(r+1)*32]) + "\n")

print(f"logo {w}x{h} {how} -> {ow}x{oh} px, {lw}x{lh} tiles ({logo_n} unique, max 127); "
      + ", ".join(f"{n} {len(t.data)}" for n, t in scenes.items()) + " scene tiles")
if logo_n > 127:
    sys.exit("mkgfx: the logo needs too many different tiles; simplify it or make it smaller")
