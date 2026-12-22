# Late frames per scene: the main loop missed VBlank, the last picture is shown
# again (a hitch in scrolling). gbprof counts, frame by frame, the VBlank ISR's
# buffer swaps (its "inc e", one per new picture) and the cycles per part.
# usage: drops.py rom.gb rom.sym FIRST_SCENE SONG SECONDS [scene ...]
#   FIRST_SCENE = the scene the ROM starts in, SONG = 1.., scenes default 1-5.
#   PEAKS=1: also what the late frames spend their time on, against the others.
# SPDX-License-Identifier: GPL-2.0-or-later
import sys, os, subprocess, tempfile
rom, sym, first, song, secs = sys.argv[1], sys.argv[2], *map(int, sys.argv[3:6])
scenes = [int(a) for a in sys.argv[6:]] or [1, 2, 3, 4, 5]
syms = []
for l in open(sym):
    if l.startswith(";") or ":" not in l.split()[0]: continue
    loc, name = l.split(); bank, addr = loc.split(":"); a = int(addr, 16)
    if "." not in name and (int(bank, 16) == 0 and a < 0x4000 or a >= 0xFF80): syms.append((a, name))
syms.sort()
at = {n: a for a, n in syms}
rom_bytes = open(rom, "rb").read(0x4000)
swap = rom_bytes.index(b"\x1c", at["VBlankISR"])        # the swap's inc e
part = {}
for (a, name), (b, _) in zip(syms, syms[1:] + [(0x10000, "")]):
    part.setdefault(name, []).append((a, min(b, 0x4000 if a < 0x4000 else 0x10000) - 1))
names = sorted(part)
ranges = [("(vectors)", 0x40, 0x4F)] + [(n, a, b) for n in names for a, b in part[n]]
gbprof = os.path.join(os.path.dirname(os.path.abspath(__file__)), "gbprof")
with tempfile.NamedTemporaryFile("w", suffix=".txt") as f:
    f.write(f"{swap:x} {swap:x}\n" + "".join(f"{a:x} {b:x}\n" for _, a, b in ranges)); f.flush()
    for scene in scenes:
        keys = [f"RIGHT:{10 * k}" for k in range(1, song)]
        keys += [f"B:{60 + 100 * k}" for k in range(1, (scene - first) % 5 + 1)]
        start, end = 700, int(secs * 59.73) - 120
        out = subprocess.run([gbprof, rom, str(end + 2), str(start), str(end)] + keys, check=True,
                             capture_output=True, text=True, env={**os.environ, "GBPROF_RANGES": f.name}).stdout
        rows = [list(map(int, l.split())) for l in out.splitlines()]
        late = [i for i, r in enumerate(rows) if r[0] == 0 and i]
        idle = next(k for k, (n, _, _) in enumerate(ranges) if n == "MainLoop") + 1
        print(f"song {song} scene {scene}: {len(late)} of {len(rows)} frames late ({100 * len(late) / len(rows):.1f} %), "
              f"idle {100 * sum(r[idle] for r in rows) / len(rows) / 70224:.1f} %")
        if os.environ.get("PEAKS") and late:
            before = {i - 1 for i in late}               # the frame that ran over
            ok = [r for i, r in enumerate(rows) if i not in before and r[0]]
            tot = {}
            for k, (n, _, _) in enumerate(ranges, 1):
                a = sum(rows[i][k] for i in before) / len(before); b = sum(r[k] for r in ok) / len(ok)
                x = tot.setdefault(n, [0, 0]); x[0] += a; x[1] += b
            for n, (a, b) in sorted(tot.items(), key=lambda x: -abs(x[1][0] - x[1][1]))[:14]:
                print(f"    {n:14s} {b:7.0f} cycles normally, {a:7.0f} when it runs over ({a - b:+.0f})")
