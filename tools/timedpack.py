# timedpack: LSDj register logs (lsdpack -r) -> a timed register stream for
# timedplay.s, which writes every register at the time LSDj wrote it.
#
# usage: timedpack.py [--lengths "S1 S2 ..."] [--slack M] [--predict FILE]
#                     out.asm songs-1.txt [songs-2.txt ...]
#   --lengths: cut song k after Sk seconds (the last value also for any songs
#   after it); lsdpack -l recorded them all for the longest
#   --slack: M-cycles a group's first timed write waits for its TIMA step at
#   least (absorbs a late timer interrupt in the album; default 16)
#   --predict: write the model's time for every write (make modelcheck compares
#   it with the bare ROM's writes)
#
# lsdpack -r logs each write with the CPU cycle (4194304 Hz) it happened at.
# Writes closer than BLOCK_GAP cycles are one block (LSDj's straight-line
# code). Blocks closer than GROUP_GAP are one group: one timer interrupt, a
# WAIT before each later block. Groups are due on a timer step (64 cycles).
#
# Timed writes. A square channel keeps its duty position across a trigger,
# so its phase depends on the exact cycle of every pitch write and trigger;
# the wave channel restarts at its trigger. These writes (NRx3 + NRx4 pairs,
# the wave reload's trigger, any other pitch write or trigger on its own)
# wait for a TIMA step and then a counted number
# of M-cycles, so they land at LSDj's cycle exactly (to the M-cycle in the
# bare build; in the album to the 7 M-cycle TIMA poll). The packer knows what
# every path of timedplay.s costs (class Model) and picks each group's due
# step so that its first timed write is reached SLACK M-cycles early. The
# other writes come at the player's pace, in LSDj's order.
#
# Tokens:
#   $80+n reg val ...   n register writes ($FF00+reg), 11 M-cycles apart
#   $00 d               end of group; the next one is due d steps later (1-255)
#   $01                 continue at $4000 of the next bank
#   $02                 end of song
#   $04 n               wait until TIMA >= n: n steps after the group was due
#   $05 reg n v1..vn    n writes to one register (LSDj's envelope steps), n 2-255
#   $06 n d reg v1 v2   timed pair: TIMA >= n, d + 16 M-cycles later reg = v1,
#                       11 M-cycles after that reg+1 = v2
#   $08 n d reg v1 v2   the same, d + 19 M-cycles, 4 M-cycles apart
#   $07 n d reg val     timed write: TIMA >= n, d + 16 M-cycles later reg = val
#   $03 wl wh m51 n d d33 d34 v51 r33 r34
#                       LSDj 9.x wave reload: NR51 = m51, NR30 = 0, wave #w
#                       (16 bytes, stored once) to wave RAM, NR30 = $80; when
#                       TIMA >= n and d + 23 M-cycles: NR33 = d33, NR34 = d34
#                       (dummy pitch + trigger), NR51 = v51, NR33 = r33,
#                       NR34 = r34 (real pitch), 5 M-cycles apart
# Song table (ROM0): SongLocations = bank (2 bytes) + address (2 bytes) per song.
# Waves: banks TP_WAVE_BANK.., 1024 per bank.
# SPDX-License-Identifier: GPL-2.0-or-later
import re
import sys

STEP = 64            # cycles per timer step (TAC = $06)
BLOCK_GAP = 200      # a gap this long (cycles) starts a new block
GROUP_GAP = 1024     # ... and this long a new group (timer interrupt)
MAX_DELAY = 255      # longer gaps get empty groups
MIN_LAST = 16        # steps after an empty group (it takes ~8 itself)
MAX_SPAN = 200       # steps a group may span (TIMA counts them up to 255)
MAX_EARLY = 16       # steps a group may start before its first write's time
MARGIN = 48          # M-cycles between a group's TIMA rewrite and the next one's interrupt
FIRST_BANK = 1
BANK_SIZE = 0x4000
T_END, T_BANK, T_STOP, T_RELOAD, T_WAIT, T_BURST, T_PAIR, T_ONE, T_PAIR16 = range(9)
RELOAD_REGS = [0x25, 0x1A] + list(range(0x30, 0x40)) + [0x1A, 0x1D, 0x1E, 0x25, 0x1D, 0x1E]
PITCH_LO = (0x13, 0x18, 0x1D, 0x22)       # NRx3 (noise: NR43), NRx4 right after it
PITCH = (0x13, 0x14, 0x18, 0x19, 0x1D, 0x1E, 0x22)
FAST_PAIR = 30       # LSDj's writes closer than this (cycles): the 16-cycle pair
SIZE = dict(wait=2, pair=6, one=5, reload=11, end=2, bank=1, stop=1)


class Model:
    """timedplay.s's cycle costs in M-cycles, counted from the first instruction
    of the timer interrupt (TimerISR in main.s; the bare ROM's vector has the
    same length). Every method takes the time a token starts (TpTick's .tok)
    and returns (write times, next token's start)."""
    ENTRY = 124     # TimerISR to the call (26), pushes (12), bank + pointer (26), peek (3), call TpVizQueue (6 + 51)

    def __init__(self, q):
        self.q = q  # a TIMA read at ISR time r sees (r + q) // 16 steps (6: every write of
                    # a test song where the model put it, in Gambatte; make modelcheck)

    def seen(self, r):
        return (r + self.q) // 16

    def first_read(self, r, period, n):
        """the first of the reads r, r + period, ... that sees step n"""
        e = self.edge(n)
        return r if r >= e else r + -(-(e - r) // period) * period

    def poll(self, p, n):
        """TP_POLL from p (its dec b) until TIMA >= n: the next instruction's time"""
        r = self.first_read(p + 3, 7, n - 1)       # phase A, reads every 7
        return self.first_read(r + 8, 7, n) + 4     # phase B

    def edge(self, n):
        """the first time a read sees step n"""
        return 16 * n - self.q

    def run(self, t, k):
        return [t + 15 + 11 * i for i in range(k)], t + 11 * k + 11

    def burst(self, t, k):
        return [t + 32 + 8 * i for i in range(k)], t + 8 * k + 31

    def wait(self, t, n):
        r = t + 24
        if self.seen(r) >= n:
            return [], r + 6
        return [], self.first_read(r + 7, 11, n) + 10

    def pair(self, t, n, d, fast):
        if fast:
            x = self.poll(t + 45, n)
            return [x + 19 + d, x + 23 + d], x + 29 + d
        x = self.poll(t + 27, n)
        return [x + 16 + d, x + 27 + d], x + 33 + d

    def one(self, t, n, d):
        x = self.poll(t + 50, n)
        return [x + 16 + d], x + 22 + d

    def reload(self, t, n, d):
        r = t + 28
        ws = [r + 10, r + 14] + [r + 77 + 5 * i for i in range(16)] + [r + 158]
        x = self.poll(r + 184, n)
        return ws + [x + 18 + d + 5 * i for i in range(5)], x + 44 + d

    def bank(self, t):
        return [], t + 74

    def end(self, t):
        """END from t: the time TIMA is rewritten"""
        r1 = t + 27
        return self.first_read(t + 31, 7, self.seen(r1) + 1) + 7

    # where the timed write sits: (poll start, write time - poll exit - d)
    def pair_anchor(self, t, which, fast):
        if fast:
            return t + 45, (19, 23)[which - 1]
        return t + 27, (16, 27)[which - 1]

    def one_anchor(self, t):
        return t + 50, 16

    def reload_anchor(self, t):
        return t + 212, 23


def first_T(tok):
    """LSDj's time of a token's first write"""
    k = tok[0]
    return (tok[1][0][2] if k == "run" else tok[2][0][1] if k == "burst" else tok[6] if k == "pair"
            else tok[5] if k == "one" else tok[5][0])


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
    def __init__(self, model, slack):
        self.m = model
        self.slack = slack
        self.banks = [bytearray()]
        self.waves = {}            # 16 bytes -> index
        self.regs = {}             # last value written per register (in song order)
        self.preds = []            # per song: [(predicted M, LSDj M, kind)]
        self.stats = dict(groups=0, empty=0, writes=0, reloads=0, run_writes=0, waits=0, bursts=0,
                          burst_writes=0, pairs=0, ones=0, merged=0, late=0, late_m=0, tight=0)

    def here(self):
        return FIRST_BANK + len(self.banks) - 1, 0x4000 + len(self.banks[-1])

    # --- a block's writes -> logical tokens (times in M-cycles from the song start)

    def tokens_of(self, ws, t0):
        toks, plain, i = [], [], 0
        T = lambda w: (w[0] - t0) // 4
        while i < len(ws):
            if is_reload(ws, i):
                toks += self.plain_toks(plain)
                plain = []
                wave = bytes(w[2] for w in ws[i + 2:i + 18])
                idx = self.waves.setdefault(wave, len(self.waves))
                v = [w[2] for w in ws[i:i + 24]]
                toks.append(["reload", 0, 0, idx, v, [T(w) for w in ws[i:i + 24]], T(ws[i + 20])])
                for w in ws[i:i + 24]:
                    self.regs[w[1]] = w[2]
                i += 24
            elif ws[i][1] in PITCH_LO and i + 1 < len(ws) and ws[i + 1][1] == ws[i][1] + 1:
                toks += self.plain_toks(plain)
                plain = []
                reg, v1, v2 = ws[i][1], ws[i][2], ws[i + 1][2]
                # the write that counts: a trigger, or a pitch's high bits
                # changing; otherwise (vibrato) the low byte
                which = 2 if v2 & 0x80 or (reg != 0x22 and (v2 ^ self.regs.get(reg + 1, ~v2)) & 7) else 1
                fast = ws[i + 1][0] - ws[i][0] < FAST_PAIR
                toks.append(["pair", 0, 0, reg, v1, v2, T(ws[i]), T(ws[i + 1]), which, fast])
                self.regs[reg], self.regs[reg + 1] = v1, v2
                i += 2
            elif ws[i][1] in PITCH or (ws[i][1] == 0x23 and ws[i][2] & 0x80):
                toks += self.plain_toks(plain)
                plain = []
                toks.append(["one", 0, 0, ws[i][1], ws[i][2], T(ws[i])])
                self.regs[ws[i][1]] = ws[i][2]
                i += 1
            else:
                plain.append((ws[i][1], ws[i][2], T(ws[i])))
                self.regs[ws[i][1]] = ws[i][2]
                i += 1
        return toks + self.plain_toks(plain)

    @staticmethod
    def plain_toks(pairs):
        """register writes: runs to one register as bursts, the rest as runs"""
        toks, i, plain = [], 0, []
        while i < len(pairs):
            j = i
            while j + 1 < len(pairs) and pairs[j + 1][0] == pairs[i][0] and j + 1 - i < 254:
                j += 1
            if j > i:
                if plain:
                    toks.append(["run", plain])
                    plain = []
                toks.append(["burst", pairs[i][0], [(v, t) for _, v, t in pairs[i:j + 1]]])
            else:
                plain.append(pairs[i])
                if len(plain) == 127:
                    toks.append(["run", plain])
                    plain = []
            i = j + 1
        if plain:
            toks.append(["run", plain])
        return toks

    # --- placing tokens into banks (also dry, for the model)

    @staticmethod
    def size(tok):
        k = tok[0]
        if k == "run":
            return 1 + 2 * len(tok[1])
        if k == "burst":
            return 3 + len(tok[2])
        return SIZE[k]

    @classmethod
    def place(cls, tok, fill):
        """-> (physical tokens with bank switches, fill afterwards)"""
        if tok[0] == "run":
            out, rest = [], tok[1]
            while rest:
                room = (BANK_SIZE - fill - 2) // 2
                if room < 1:
                    out.append(["bank"])
                    fill = 0
                    continue
                part, rest = rest[:room], rest[room:]
                out.append(["run", part])
                fill += 1 + 2 * len(part)
            return out, fill
        n = cls.size(tok)
        if fill + n + 1 > BANK_SIZE:
            return [["bank"], tok], n
        return [tok], fill + n

    # --- the model: one group at due step s

    def timed(self, p, off, target):
        """a timed write: poll from p, write at poll exit + off + d. -> (n, d, slack, late)"""
        m = self.m
        n = max(1, m.seen(target) + 1)
        while n >= 1:
            x = m.poll(p, n)
            if x + off <= target:
                return n, target - x - off, m.edge(n) - (p + 11), 0
            n -= 1
        n = max(1, m.seen(p + 3))
        return n, 0, m.edge(n) - (p + 11), m.poll(p, n) + off - target

    def sim_tok(self, tok, t, s, out):
        """runs one physical token from t (group due at step s), choosing its n
        and d; appends (write time, LSDj time, kind) to out. -> next t"""
        m, base = self.m, 16 * s
        k = tok[0]
        if k == "run":
            ws, t2 = m.run(t, len(tok[1]))
            out += [(w, T, "w") for w, (_, _, T) in zip(ws, tok[1])]
        elif k == "burst":
            ws, t2 = m.burst(t, len(tok[2]))
            out += [(w, T, "b") for w, (_, T) in zip(ws, tok[2])]
        elif k == "wait":
            ws, t2 = m.wait(t, tok[1])
        elif k == "pair":
            which, fast = tok[8], tok[9]
            p, off = m.pair_anchor(t, which, fast)
            n, d, slack, late = self.timed(p, off, tok[5 + which] - base)
            tok[1], tok[2] = n, d
            ws, t2 = m.pair(t, n, d, fast)
            kinds = ("a", "p") if which == 1 else ("p", "a")
            out += [(ws[0], tok[6], kinds[0]), (ws[1], tok[7], kinds[1])]
            out.append(("anchor", slack, late))
        elif k == "one":
            p, off = m.one_anchor(t)
            n, d, slack, late = self.timed(p, off, tok[5] - base)
            tok[1], tok[2] = n, d
            ws, t2 = m.one(t, n, d)
            out.append((ws[0], tok[5], "a"))
            out.append(("anchor", slack, late))
        elif k == "reload":
            p, off = m.reload_anchor(t)
            n, d, slack, late = self.timed(p, off, tok[6] - base)
            tok[1], tok[2] = n, d
            ws, t2 = m.reload(t, n, d)
            out += [(w, T, "a" if i == 20 else "r") for i, (w, T) in enumerate(zip(ws, tok[5]))]
            out.append(("anchor", slack, late))
        elif k == "bank":
            ws, t2 = m.bank(t)
        else:
            raise ValueError(k)
        return t2

    def sim_block(self, toks, t, s, fill, out):
        """the tokens of one block from t: -> (t, fill, physical tokens)"""
        phys = []
        for tok in toks:
            ps, fill = self.place(tok, fill)
            for p in ps:
                t = self.sim_tok(p, t, s, out)
            phys += ps
        return t, fill, phys

    def sim_group(self, blocks, s, fill):
        """-> (physical tokens, [(write M, LSDj M, kind)], anchors [(slack, late)], end t, fill)"""
        m = self.m
        t, out, phys = m.ENTRY, [], []
        for bi, toks in enumerate(blocks):
            if bi > 0:
                t, fill, ps = self.choose_wait(toks, t, s, fill)
                phys += ps
            t, fill, ps = self.sim_block(toks, t, s, fill, out)
            phys += ps
        writes = [o for o in out if o[0] != "anchor"]
        anchors = [o[1:] for o in out if o[0] == "anchor"]
        return phys, writes, anchors, t, fill

    def choose_wait(self, toks, t, s, fill):
        """a WAIT before a later block of a group: the n whose first write lands
        closest to its LSDj time, early enough for the block's timed writes
        (slack), or none. -> (t, fill, physical tokens)"""
        m = self.m
        first = toks[0]
        target = first_T(first) - 16 * s
        lo = m.seen(t + 28) + 1         # the smallest n that waits at all
        best = None
        for n in [None] + list(range(max(lo, m.seen(target) + 2), lo - 1, -1)):
            ps, f2 = self.place(["wait", n], fill) if n else ([], fill)
            t2 = t
            for p in ps:
                t2 = self.sim_tok(p, t2, s, [])
            out = []
            self.sim_block([list(x) for x in toks], t2, s, f2, out)
            w0 = next(o[0] for o in out if o[0] != "anchor")
            a = next((a for a in out if a[0] == "anchor"), None)
            ok = a is None or (a[1] >= self.slack and a[2] == 0)
            score = (not ok, abs(w0 - target), n is not None)
            if best is None or score < best[0]:
                best = (score, n)
        if best[1] is None:
            return t, fill, []
        ps, fill = self.place(["wait", best[1]], fill)
        for p in ps:
            t = self.sim_tok(p, t, s, [])
        self.stats["waits"] += 1
        return t, fill, ps

    def plan(self, blocks, fill):
        """the due step s for a group: its first timed write SLACK early, or (no
        timed writes) its first write closest to LSDj's time. -> (s, sim result)"""
        def sim(s):
            return self.sim_group([[list(x) for x in b] for b in blocks], s, fill)
        s = (first_T(blocks[0][0]) - self.m.ENTRY - 15) // 16     # the first write near its time
        r = sim(s)
        writes, anchors = r[1], r[2]
        if not anchors:
            w, T, _ = writes[0]
            s += round((T - 16 * s - w) / 16)
            return s, sim(s)
        # move it until the first timed write is reached SLACK early (not more
        # than a step more; at most MAX_EARLY steps before the natural start),
        # then a few steps earlier if a later one is late
        s0, seen, best = s, set(), None
        while s not in seen and s0 - MAX_EARLY <= s <= s0 + MAX_EARLY:
            seen.add(s)
            slack, late = r[2][0]
            if best is None or (-late, min(slack, self.slack)) > best[0]:
                best = ((-late, min(slack, self.slack)), s, r)
            if late or slack < self.slack:
                s -= max(1, -(-(late + self.slack - slack) // 16))
            elif slack >= self.slack + 16:
                s += (slack - self.slack) // 16
            else:
                break
            r = sim(s)
        else:
            _, s, r = best
        if any(a[1] for a in r[2][1:]):
            for s2 in range(s - 1, s - 5, -1):
                r2 = sim(s2)
                if not any(a[1] for a in r2[2]):
                    return s2, r2
        return s, r

    # --- emitting

    def put(self, token):
        """append a token's bytes (bank switches are in the token list already)"""
        if len(self.banks[-1]) + len(token) > BANK_SIZE:
            raise AssertionError("bank overflow")
        self.banks[-1] += bytes(token)

    def emit(self, tok):
        k = tok[0]
        if k == "bank":
            self.banks[-1].append(T_BANK)
            self.banks.append(bytearray())
        elif k == "run":
            b = [0x80 | len(tok[1])]
            for reg, val, _ in tok[1]:
                b += [reg, val]
            self.put(b)
            self.stats["run_writes"] += len(tok[1])
        elif k == "burst":
            self.put([T_BURST, tok[1], len(tok[2])] + [v for v, _ in tok[2]])
            self.stats["bursts"] += 1
            self.stats["burst_writes"] += len(tok[2])
        elif k == "wait":
            self.put([T_WAIT, tok[1]])
        elif k == "pair":
            n, d, reg, v1, v2 = tok[1:6]
            assert 1 <= n <= 255 and 0 <= d <= 255, tok
            self.put([T_PAIR16 if tok[9] else T_PAIR, n, d, reg, v1, v2])
            self.stats["pairs"] += 1
        elif k == "one":
            n, d, reg, v = tok[1:5]
            assert 1 <= n <= 255 and 0 <= d <= 255, tok
            self.put([T_ONE, n, d, reg, v])
            self.stats["ones"] += 1
        elif k == "reload":
            n, d, idx, v = tok[1:5]
            assert 1 <= n <= 255 and 0 <= d <= 255, tok
            self.put([T_RELOAD, idx & 0xFF, idx >> 8, v[0], n, d, v[19], v[20], v[21], v[22], v[23]])
            self.stats["reloads"] += 1
        elif k == "end":
            self.put([T_END, tok[1]])
        elif k == "stop":
            self.put([T_STOP])
        else:
            raise ValueError(k)

    def emit_end(self, kind, d=0):
        """END d (+ empty groups across long gaps) or STOP, with bank switches"""
        toks = []
        if kind == "stop":
            toks.append(["stop"])
        else:
            while d > MAX_DELAY:
                k = min(MAX_DELAY, d - MIN_LAST)
                toks.append(["end", k])
                d -= k
                self.stats["empty"] += 1
            toks.append(["end", d])
        for tok in toks:
            ps, _ = self.place(tok, len(self.banks[-1]))
            for p in ps:
                self.emit(p)

    def end_fill(self, fill, d):
        """the fill after END d and its empty groups"""
        n = 1
        while d > MAX_DELAY:
            d -= min(MAX_DELAY, d - MIN_LAST)
            n += 1
        for _ in range(n):
            _, fill = self.place(["end", 0], fill)
        return fill

    def song(self, writes):
        start = self.here()
        t0 = writes[0][0]
        self.regs = {}
        # blocks -> groups: blocks less than GROUP_GAP after the group's first
        groups = []
        for t, ws in blocks_of(writes):
            if groups and t - groups[-1][0] < GROUP_GAP:
                groups[-1][1].append(ws)
            else:
                groups.append((t, [ws]))
        groups = [[self.tokens_of(ws, t0) for ws in bl] for _, bl in groups]
        copy = lambda blocks: [[list(x) for x in b] for b in blocks]
        preds = []
        fill = len(self.banks[-1])
        g, cur = 0, None
        while g < len(groups):
            if cur is None:
                cur = self.plan(groups[g], fill)
            s, (phys, writes_, anchors, t_end, _) = cur
            nxt = None
            if g + 1 < len(groups):
                # the next group's step, planned at the fill it will start at
                after = self.sim_fill(phys, fill)
                nf = self.end_fill(after, 1)
                for _ in range(4):
                    nxt = self.plan(groups[g + 1], nf)
                    nf2 = self.end_fill(after, nxt[0] - s)
                    if nf2 == nf:
                        break
                    nf = nf2
                s2 = nxt[0]
                span = (max(16 * s2 + w for w, _, _ in nxt[1][1]) - 16 * s) // 16 + 1
                if 16 * (s2 - s) - self.m.q < self.m.end(t_end) + MARGIN and span < MAX_SPAN:
                    # too close: the next group joins this one (WAITs keep its
                    # times). Its step stays: the END before it is out already
                    groups[g] = groups[g] + groups[g + 1]
                    del groups[g + 1]
                    cur = (s, self.sim_group(copy(groups[g]), s, fill))
                    self.stats["merged"] += 1
                    continue
            for p in phys:
                self.emit(p)
            preds += [(16 * s + w, T, k) for w, T, k in writes_]
            self.stats["groups"] += 1
            self.stats["writes"] += len(writes_)
            for slack, late in anchors:
                if late:
                    self.stats["late"] += 1
                    self.stats["late_m"] += late
                elif slack < self.slack:
                    self.stats["tight"] += 1
            if nxt is None:
                self.emit_end("stop")
                break
            assert nxt[0] - s >= 1, "groups out of order"
            self.emit_end("end", nxt[0] - s)
            fill = len(self.banks[-1])
            g += 1
            # the next group at its step, at the real fill (the same as planned)
            cur = (nxt[0], self.sim_group(copy(groups[g]), nxt[0], fill))
        self.preds.append(preds)
        last = max(T for _, T, _ in preds)
        return start, last * 4 / 4194304

    def sim_fill(self, phys, fill):
        for p in phys:
            fill = 0 if p[0] == "bank" else fill + self.size(p)
        return fill


def main():
    args = sys.argv[1:]
    lengths, slack, predict, q = [], 16, None, 6
    while args and args[0].startswith("--"):
        opt, val, args = args[0], args[1], args[2:]
        if opt == "--lengths":
            lengths = [float(x) for x in val.split()]
        elif opt == "--slack":
            slack = int(val)
        elif opt == "--predict":
            predict = val
        elif opt == "--q":
            q = int(val)
        else:
            sys.exit(f"unknown option {opt}")
    out = args[0]
    # songs-N.txt from lsdpack -r: in song order (N), not in the shell's order
    logs = sorted(args[1:], key=lambda p: int(re.search(r'-(\d+)\.txt$', p).group(1)))
    p = Packer(Model(q), slack)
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
    if predict:
        with open(predict, "w") as f:
            for k, preds in enumerate(p.preds):
                f.write(f"song {k + 1}\n")
                for w, T, kind in preds:
                    f.write(f"{w} {T} {kind}\n")
    s = p.stats
    size = sum(len(b) for b in p.banks)
    print(f"{s['groups']} groups (+{s['empty']} empty, {s['merged']} merged, {s['waits']} waits inside), "
          f"{s['pairs']} timed pairs, {s['ones']} timed single writes, {s['reloads']} wave reloads, {len(p.waves)} waves, "
          f"{s['bursts']} bursts ({s['burst_writes']} writes), {s['run_writes']} other writes; "
          f"timed writes late: {s['late']} ({s['late_m']} M-cycles), with less slack: {s['tight']}; "
          f"stream {size} bytes in {len(p.banks)} banks, waves in bank {wave_bank}")


if __name__ == "__main__":
    main()
