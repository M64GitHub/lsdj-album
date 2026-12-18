# Music tick timing from `GBPROF_TICKS=1 gbprof ...`: how late each tick started
# after its timer overflow (TIMA: 182 steps of 64 cycles = 11648 cycles), and
# overflows without a tick (lost: the music runs slow there, and the WAV
# channel's sample stream breaks up).
# usage: ticks.py ticks.txt [label [skip_seconds]]
# SPDX-License-Identifier: GPL-2.0-or-later
import sys
t = [int(x) for x in open(sys.argv[1])]
label = sys.argv[2] if len(sys.argv) > 2 else ""
skip = float(sys.argv[3]) if len(sys.argv) > 3 else 0
t = [x for x in t if x - t[0] >= skip * 4194304]
P = 182 * 64
ph = [(x - t[0]) % P for x in t]                  # phase of each start in the period
buckets = {}
for p in ph: buckets.setdefault(p // 256, []).append(p)
base = min(max(buckets.values(), key=len))         # on time: the earliest of the most common phase
late = sorted(((x - t[0]) % P - base) % P // 4 for x in t)   # M-cycles
t0 = t[0] - ((t[0] - t[0]) % P - base) % P        # overflow time of the first tick
slots = round((t[-1] - t0 - late[0] * 4) / P) + 1
lost = slots - len(t)
secs = (t[-1] - t[0]) / 4194304
def pct(p): return late[min(len(late) - 1, int(p * len(late)))]
print(f"{label:10} {len(t)} ticks, {secs:.1f} s: lost {lost}; late (M-cycles) median {pct(.5)}, "
      f"99% {pct(.99)}, 99.9% {pct(.999)}, max {late[-1]} ({late[-1] / 2912:.0%} of a tick)")
