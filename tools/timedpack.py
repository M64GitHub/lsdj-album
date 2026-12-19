# timedpack: LSDj register logs (lsdpack -r) -> a timed register stream for
# timedplay.s, which writes every register at the time LSDj wrote it.
#
# usage: timedpack.py [--lengths "S1 S2 ..."] out.asm songs-1.txt [songs-2.txt ...]
#   --lengths: cut song k after Sk seconds (the last value also for any songs
#   after it); lsdpack -l recorded them all for the longest
#
# lsdpack -r logs each write with the CPU cycle (4194304 Hz) it happened at.
# Writes closer than BLOCK_GAP cycles are one block (LSDj's straight-line
# code), written back to back. Blocks closer than GROUP_GAP are one group: one
# timer interrupt, a WAIT before each later block. A group is due at its first
# write's time, rounded to STEP cycles (one TIMA step at 65536 Hz); a WAIT
# holds the next block until its own time (cheaper than another interrupt for
# short gaps, and exact to a step even when other interrupts cut in). Tokens:
#   $80+n reg val ...   n register writes ($FF00+reg), back to back (n 1-127)
#   $00 d               end of group; the next one is due d steps later (1-255)
#   $01                 continue at $4000 of the next bank
#   $02                 end of song
#   $04 n               wait until TIMA >= n: n steps after the group was due
#   $05 reg n v1..vn    n writes to one register (LSDj's envelope steps), n 2-255
#   $03 wl wh m51 d33 d34 v51 r33 r34
#                       LSDj 9.x wave reload, with LSDj's spacing: NR51 = m51,
#                       NR30 = 0, wave #w (16 bytes, stored once) to wave RAM,
#                       NR30 = $80, NR33 = d33, NR34 = d34 (dummy pitch +
#                       trigger), NR51 = v51, NR33 = r33, NR34 = r34 (real pitch)
# Song table (ROM0): SongLocations = bank (2 bytes) + address (2 bytes) per song.
# Waves: banks TP_WAVE_BANK.., 1024 per bank.
# SPDX-License-Identifier: GPL-2.0-or-later
import re
import sys

STEP = 64            # cycles per timer step (TAC = $06)
BLOCK_GAP = 200      # a gap this long (cycles) starts a new block
GROUP_GAP = 1024     # ... and this long a new group (timer interrupt)
MAX_DELAY = 255      # longer gaps get empty groups
FIRST_BANK = 1
BANK_SIZE = 0x4000
T_END, T_BANK, T_STOP, T_RELOAD, T_WAIT, T_BURST = 0, 1, 2, 3, 4, 5
RELOAD_REGS = [0x25, 0x1A] + list(range(0x30, 0x40)) + [0x1A, 0x1D, 0x1E, 0x25, 0x1D, 0x1E]


def read_log(path):
    """[(cycle, reg, value)] from an lsdpack -r dump ("%08x ffRR=VV", delta cycles)"""
    out, t = [], 0
    for line in open(path):
        d, w = line.split()
        t += int(d, 16)
        reg, val = w.split("=")
        out.append((t, int(reg[2:], 16), int(val, 16)))
    return out


def blocks_of(writes):
    """split into blocks at gaps >= BLOCK_GAP: [(time, [writes])]"""
    blocks = []
    for w in writes:
        if blocks and w[0] - blocks[-1][1][-1][0] < BLOCK_GAP:
            blocks[-1][1].append(w)
        else:
            blocks.append((w[0], [w]))
    return blocks


def is_reload(ws, i):
    if i + len(RELOAD_REGS) > len(ws):
        return False
    regs = [w[1] for w in ws[i:i + len(RELOAD_REGS)]]
    return (regs == RELOAD_REGS and ws[i + 1][2] == 0x00 and ws[i + 18][2] == 0x80
            and ws[i + 20][2] & 0x80 and not ws[i + 23][2] & 0x80)


class Packer:
    def __init__(self):
        self.banks = [bytearray()]
        self.waves = {}            # 16 bytes -> index
        self.stats = dict(groups=0, empty=0, writes=0, reloads=0, run_writes=0, waits=0, bursts=0, burst_writes=0)

    def here(self):
        return FIRST_BANK + len(self.banks) - 1, 0x4000 + len(self.banks[-1])

    def put(self, token):
        """append a token; move to the next bank first if it would not fit"""
        if len(self.banks[-1]) + len(token) + 1 > BANK_SIZE:
            self.banks[-1].append(T_BANK)
            self.banks.append(bytearray())
        self.banks[-1] += bytes(token)

    def run(self, pairs):
        """register writes: runs to one register as bursts, the rest as runs"""
        i, plain = 0, []
        while i < len(pairs):
            j = i
            while j + 1 < len(pairs) and pairs[j + 1][0] == pairs[i][0] and j + 1 - i < 254:
                j += 1
            if j - i + 1 >= 2:
                self.plain(plain)
                plain = []
                self.put([T_BURST, pairs[i][0], j - i + 1] + [v for _, v in pairs[i:j + 1]])
                self.stats["bursts"] += 1
                self.stats["burst_writes"] += j - i + 1
            else:
                plain.append(pairs[i])
            i = j + 1
        self.plain(plain)

    def plain(self, pairs):
        while pairs:
            room = (BANK_SIZE - len(self.banks[-1]) - 2) // 2
            if room < 1:
                self.banks[-1].append(T_BANK)
                self.banks.append(bytearray())
                continue
            n = min(len(pairs), 127, room)
            tok = [0x80 | n]
            for reg, val in pairs[:n]:
                tok += [reg, val]
            self.put(tok)
            self.stats["run_writes"] += n
            pairs = pairs[n:]

    def group(self, ws):
        pairs, i = [], 0
        while i < len(ws):
            if is_reload(ws, i):
                self.run(pairs)
                pairs = []
                wave = bytes(w[2] for w in ws[i + 2:i + 18])
                idx = self.waves.setdefault(wave, len(self.waves))
                v = [w[2] for w in ws[i:i + 24]]
                self.put([T_RELOAD, idx & 0xFF, idx >> 8, v[0], v[19], v[20], v[21], v[22], v[23]])
                self.stats["reloads"] += 1
                i += 24
            else:
                pairs.append((ws[i][1], ws[i][2]))
                i += 1
        self.run(pairs)
        self.stats["writes"] += len(ws)

    def song(self, writes):
        start = self.here()
        t0 = writes[0][0]
        # blocks with their due step; a block on the same step as the one
        # before joins it. Groups: blocks less than GROUP_GAP apart.
        blocks = []
        for t, ws in blocks_of(writes):
            s = round((t - t0) / STEP)
            if blocks and s <= blocks[-1][0]:
                blocks[-1][1].extend(ws)
            else:
                blocks.append((s, list(ws), t))
        sched = []          # (step, [(step, writes)])
        for s, ws, t in blocks:
            if sched and (s - sched[-1][0]) * STEP < GROUP_GAP and s - sched[-1][0] <= 255:
                sched[-1][1].append((s, ws))
            else:
                sched.append((s, [(s, ws)]))
        for k, (s, bl) in enumerate(sched):
            for bs, ws in bl:
                if bs != s:
                    self.put([T_WAIT, bs - s])
                    self.stats["waits"] += 1
                self.group(ws)
            self.stats["groups"] += 1
            if k + 1 == len(sched):
                self.put([T_STOP])
                break
            d = sched[k + 1][0] - s
            while d > MAX_DELAY:            # empty groups across long gaps
                self.put([T_END, MAX_DELAY])
                d -= MAX_DELAY
                self.stats["empty"] += 1
            self.put([T_END, d])
        return start, (sched[-1][0] * STEP) / 4194304


def main():
    args = sys.argv[1:]
    lengths = []
    if args[0] == "--lengths":
        lengths = [float(x) for x in args[1].split()]
        args = args[2:]
    out = args[0]
    # songs-N.txt from lsdpack -r: in song order (N), not in the shell's order
    logs = sorted(args[1:], key=lambda p: int(re.search(r'-(\d+)\.txt$', p).group(1)))
    p = Packer()
    songs = []
    for k, path in enumerate(logs):
        writes = read_log(path)
        if lengths:
            cut = lengths[min(k, len(lengths) - 1)] * 4194304
            writes = [w for w in writes if w[0] - writes[0][0] < cut]
        start, secs = p.song(writes)
        songs.append(start)
        print(f"{path}: {len(writes)} writes, {secs:.1f} s")
    wave_bank = FIRST_BANK + len(p.banks)
    assert wave_bank + len(p.waves) // 1024 < 256, "wave banks must stay below 256"
    with open(out, "w") as f:
        f.write("; generated by tools/timedpack.py from LSDj register logs: do not edit\n")
        f.write(f"DEF TP_WAVE_BANK EQU {wave_bank}\nEXPORT TP_WAVE_BANK\n\n")
        f.write('SECTION "tp_songs", ROM0\nSongLocations::\n')
        for bank, addr in songs:
            f.write(f"    db {bank & 0xFF}, {bank >> 8}, LOW(${addr:04X}), HIGH(${addr:04X})\n")
        f.write("SongLocationsEnd::\n")
        def dump(name, bank, data):
            f.write(f'\nSECTION "{name}", ROMX, BANK[{bank}]\n')
            for i in range(0, len(data), 16):
                f.write("    db " + ",".join(f"${b:02X}" for b in data[i:i + 16]) + "\n")
        for i, data in enumerate(p.banks):
            dump(f"tp_stream_{i}", FIRST_BANK + i, data)
        waves = sorted(p.waves, key=p.waves.get)
        for i in range(0, len(waves), 1024):
            dump(f"tp_waves_{i // 1024}", wave_bank + i // 1024, b"".join(waves[i:i + 1024]))
    s = p.stats
    size = sum(len(b) for b in p.banks)
    print(f"{s['groups']} groups (+{s['empty']} empty, {s['waits']} waits inside), {s['reloads']} wave reloads, {len(p.waves)} waves, "
          f"{s['bursts']} bursts ({s['burst_writes']} writes), {s['run_writes']} other writes; "
          f"stream {size} bytes in {len(p.banks)} banks, waves in bank {wave_bank}")


if __name__ == "__main__":
    main()
