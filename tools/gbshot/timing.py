# Music timing: the sound register writes a ROM made (gbshot --writes) against
# LSDj's own (lsdpack -r logs, work/NAME/raw/songs-N.txt). Each song start in
# the ROM begins with NR52 = 0 (the player's sound off; the emulator also logs
# the register clears that follow); a song is then matched from its first write.
# Per song: are all writes there, in order, with the same values? How far off
# LSDj's times are they (relative to the median: the start is arbitrary)?
# usage: timing.py writes.txt label songs-1.txt [songs-2.txt ...]
# SPDX-License-Identifier: GPL-2.0-or-later
import re
import sys


def lsdj_log(path):
    rows, t = [], 0
    for line in open(path):
        d, w = line.split()
        t += int(d, 16)
        reg, val = w.split("=")
        rows.append((t, int(reg[2:], 16), int(val, 16)))
    return rows


played = []
for line in open(sys.argv[1]):
    c, w = line.split()
    reg, val = w.split("=")
    played.append((int(c), int(reg[2:], 16), int(val, 16)))
label = sys.argv[2]
logs = sorted(sys.argv[3:], key=lambda p: int(re.search(r"-(\d+)\.txt$", p).group(1)))
starts = [i for i, r in enumerate(played) if r[1] == 0x26 and r[2] == 0] + [len(played)]
for k, path in enumerate(logs):
    if k + 1 >= len(starts):
        break
    ref = lsdj_log(path)
    seg = played[starts[k] + 1:starts[k + 1]]
    i0 = next((i for i, r in enumerate(seg) if r[1:] == ref[0][1:]), None)
    if i0 is None:
        continue
    seg = seg[i0:]
    n = min(len(ref), len(seg))
    if n < 1000:
        continue
    bad = next((i for i in range(n) if seg[i][1:] != ref[i][1:]), None)
    timed = [(b[0] - seg[0][0]) - (a[0] - ref[0][0]) for a, b in zip(ref[:n], seg[:n])]
    off = sorted(timed)
    med = off[n // 2]
    rel = [o - med for o in off]
    tenth = max(1, n // 10)
    drift = sorted(timed[-tenth:])[tenth // 2] - sorted(timed[:tenth])[tenth // 2]
    secs = (ref[n - 1][0] - ref[0][0]) / 4194304
    same = "all identical" if bad is None else f"DIFFERENT from write {bad}"
    print(f"{label} song {k + 1}: {n} writes ({secs:.0f} s) {same}; cycles off LSDj: "
          f"1% {rel[n // 100]:+d}, 99% {rel[n * 99 // 100]:+d}, max {rel[-1]:+d}; drift (last - first tenth) {drift:+d}")
