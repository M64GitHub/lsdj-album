# Cycles per routine from gbprof's output, as a share of the frame time.
# usage: profreport.py prof.txt rom.sym FRAMES [TOP]
#   Routines are the nearest global symbol (ROM0 and HRAM); the idle loop shows
#   as MainLoop (its halt). Code without a label (the interrupt vectors at
#   $40-$5F) counts towards the symbol before it.
# SPDX-License-Identifier: GPL-2.0-or-later
import sys, bisect
prof = [(int(a, 16), int(b)) for a, b in (l.split() for l in open(sys.argv[1]))]
frames, top = int(sys.argv[3]), int(sys.argv[4]) if len(sys.argv) > 4 else 25
syms = []
for l in open(sys.argv[2]):
    if l.startswith(";") or ":" not in l.split()[0]: continue   # comments, constants
    loc, name = l.split(); bank, addr = loc.split(":"); a = int(addr, 16)
    if "." not in name and (int(bank, 16) == 0 and a < 0x4000 or a >= 0xFF80): syms.append((a, name))
syms.sort(); keys = [a for a, _ in syms]
tot = {}
for pc, cyc in prof:
    if 0x4000 <= pc < 0x8000: name = "(ROMX)"
    elif 0x8000 <= pc < 0xFF80: name = "(RAM!)"
    elif 0x40 <= pc < 0x60: name = "(vectors)"
    else:
        i = bisect.bisect_right(keys, pc) - 1
        name = syms[i][1] if i >= 0 else "?"
    tot[name] = tot.get(name, 0) + cyc
frame = 70224 * frames
for name, cyc in sorted(tot.items(), key=lambda x: -x[1])[:top]:
    print(f"{100 * cyc / frame:6.2f}%  {cyc // frames:6d} cycles/frame  {name}")
