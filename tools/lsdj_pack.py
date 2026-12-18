# Build one LSDj save holding several songs: the working song of each input
# save (the song LSDj has open, e.g. a fresh swm2lsdj conversion) goes into
# its own slot, compressed the way LSDj saves songs.
# usage: lsdj_pack.py OUT.sav IN.sav[:NAME] [IN2.sav[:NAME] ...]
#   OUT gets the first input's working song and an empty file table, then
#   slots 1, 2, ... in argument order. NAME: up to 8 of A-Z 0-9 x and space
#   (default: from the file name). OUT must not exist.
# Check:  make SAVE=out songs   (the .gb next to OUT is your LSDj ROM)
# SPDX-License-Identifier: GPL-2.0-or-later
import os, re, sys

DEF_INSTR = bytes([0xA8,0,0,0xFF,0,0,3,0,0,0xD0,0,0,0,0xF3,0,0])
DEF_WAVE  = bytes([0x8E,0xCD,0xCC,0xBB,0xAA,0xA9,0x99,0x88,0x87,0x76,0x66,0x55,0x54,0x43,0x32,0x31])
BLOCK, FIRST, NBLOCKS = 0x200, 0x8200, 191

def tokens(song):
    """LSDj compression as a list of commands (byte strings), none split across blocks."""
    out, i, n = [], 0, len(song)
    while i < n:
        for default, code in ((DEF_INSTR, 0xF1), (DEF_WAVE, 0xF0)):
            k = 0
            while k < 255 and song[i + 16*k : i + 16*k + 16] == default:
                k += 1
            if k:
                out.append(bytes([0xE0, code, k])); i += 16 * k
                break
        else:
            b, run = song[i], 1
            while i + run < n and run < 255 and song[i + run] == b:
                run += 1
            if b in (0xC0, 0xE0):          # escape bytes: never in a run
                out.append(bytes([b, b])); i += 1
            elif run >= 4:
                out.append(bytes([0xC0, b, run])); i += run
            else:
                out.append(bytes([b])); i += 1
    out.append(bytes([0xE0, 0xFF]))        # end of song
    return out

def decompress(sav, first_block):
    pos, out = FIRST + first_block * BLOCK, bytearray()
    while True:
        b = sav[pos]; pos += 1
        if b == 0xC0:
            v = sav[pos]; pos += 1
            if v == 0xC0: out.append(0xC0)
            else: out += bytes([v]) * sav[pos]; pos += 1
        elif b == 0xE0:
            v = sav[pos]; pos += 1
            if v == 0xE0: out.append(0xE0)
            elif v == 0xF1: out += DEF_INSTR * sav[pos]; pos += 1
            elif v == 0xF0: out += DEF_WAVE * sav[pos]; pos += 1
            elif v == 0xFF: return bytes(out)
            else: pos = FIRST + (v - 1) * BLOCK
        else:
            out.append(b)

def store(sav, slot, song):
    """Write song (0x8000 bytes) into free blocks for slot; returns blocks used."""
    free = [j for j in range(NBLOCKS) if sav[0x8141 + j] == 0xFF]
    blocks, data, pos = [], bytearray(), 0
    def new_block():
        if len(blocks) == len(free):
            sys.exit("lsdj_pack: save is full")
        blocks.append(free[len(blocks)])
    new_block()
    for t in tokens(song):
        if pos + len(t) > BLOCK - 2:       # keep room for the jump "E0 nn"
            new_block()
            data += bytes([0xE0, blocks[-1] + 1]) + bytes(BLOCK - pos - 2)
            pos = 0
        data += t; pos += len(t)
    data += bytes(BLOCK - pos)
    for k, j in enumerate(blocks):
        sav[FIRST + j*BLOCK : FIRST + (j+1)*BLOCK] = data[k*BLOCK : (k+1)*BLOCK]
        sav[0x8141 + j] = slot
    return len(blocks)

def valid_song(s):
    return len(s) == 0x8000 and s[0x1E78:0x1E7A] == s[0x3E80:0x3E82] == s[0x7FF0:0x7FF2] == b"rb"

def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__ or "usage: lsdj_pack.py OUT.sav IN.sav[:NAME] ...")
    out_path, inputs = sys.argv[1], sys.argv[2:]
    if os.path.exists(out_path):
        sys.exit(f"lsdj_pack: {out_path} exists; not overwriting")
    if len(inputs) > 32:
        sys.exit("lsdj_pack: at most 32 songs")
    songs = []
    for arg in inputs:
        path, _, name = arg.partition(":")
        if not name:
            name = re.sub(r"[^A-Z0-9]", "", os.path.splitext(os.path.basename(path))[0].upper())
        name = name[:8]
        if not re.fullmatch(r"[A-Z0-9x ]{1,8}", name):
            sys.exit(f"lsdj_pack: bad song name {name!r} (A-Z 0-9 x space, up to 8)")
        d = open(path, "rb").read()
        if len(d) != 0x20000 or d[0x813E:0x8140] != b"jk":
            sys.exit(f"lsdj_pack: {path} is not a 128 KB LSDj save")
        if not valid_song(d[:0x8000]):
            sys.exit(f"lsdj_pack: {path} has no valid working song")
        songs.append((path, name, d))

    sav = bytearray(songs[0][2])
    sav[0x8000:0x8100] = bytes(0x100)      # names
    sav[0x8100:0x8120] = bytes(0x20)       # versions
    sav[0x8140] = 0xFF                     # working song not loaded from a slot
    sav[0x8141:0x8141 + NBLOCKS] = b"\xFF" * NBLOCKS
    sav[FIRST:] = bytes(len(sav) - FIRST)
    for slot, (path, name, d) in enumerate(songs):
        song = d[:0x8000]
        n = store(sav, slot, song)
        first = next(j for j in range(NBLOCKS) if sav[0x8141 + j] == slot)
        assert decompress(sav, first) == song, "round trip failed"
        sav[0x8000 + slot*8 : 0x8008 + slot*8] = name.encode("latin-1").ljust(8, b"\0")
        print(f"slot {slot+1}: {name:8} {n:2d} blocks  <- {path}")
    with open(out_path, "wb") as f:
        f.write(sav)

if __name__ == "__main__":
    main()
