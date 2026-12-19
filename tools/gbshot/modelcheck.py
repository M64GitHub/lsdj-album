# The packer's cycle model against the ROM: are the bare ROM's writes (gbshot
# --writes) on the M-cycles timedpack.py predicted (--predict)? Song 1, up to
# the end of the log. A constant offset is fine; anything else means the model
# and timedplay.s disagree (see class Model in tools/timedpack.py).
# usage: modelcheck.py writes.txt songs.pred
# SPDX-License-Identifier: GPL-2.0-or-later
import collections
import sys

pred = []
for line in open(sys.argv[2]):
    f = line.split()
    if f[0] == "song":
        if pred:
            break
        continue
    pred.append((int(f[0]), int(f[1]), f[2]))
played = []
for line in open(sys.argv[1]):
    c, w = line.split()
    reg, val = w.split("=")
    played.append((int(c), int(reg[2:], 16), int(val, 16)))
st = next(i for i, r in enumerate(played) if r[1] == 0x26 and r[2] == 0)
seg = played[st + 1:]
seg = seg[next(i for i, r in enumerate(seg) if r[1] == 0x26 and r[2] == 0x80):]
n = min(len(seg), len(pred))
res = [seg[i][0] // 4 - pred[i][0] for i in range(n)]
base = res[0]
bad = [i for i in range(n) if res[i] != base]
print(f"model check: {n - len(bad)} of {n} writes on the predicted M-cycle")
for i in bad[:10]:
    print(f"  write {i}: {res[i] - base:+d} M-cycles ({pred[i][2]}), the one before {res[i - 1] - base:+d}")
c = collections.Counter(r - base for r in res if r != base)
if c:
    print("  off by:", c.most_common(8))
