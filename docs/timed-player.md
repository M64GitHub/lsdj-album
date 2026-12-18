# The timed player: replaying LSDj at its own clock

lsdj-album plays LSDj songs from a recording of LSDj's sound register writes. Until December
2026 it used [lsdpack](https://github.com/jkotlinski/lsdpack)'s format and player, which replay
the writes one LSDj sound-engine step at a time. This document describes what that loses with
LSDj 9.x, how it shows up in the sound, and the replacement: a packer and player that write every
register at the CPU cycle LSDj wrote it (to one timer step, 64 cycles), measured against LSDj
itself.

All cycle counts are T-cycles of the DMG (4,194,304 Hz); an M-cycle is 4 of them. Numbers come
from Gambatte (the emulator core inside lsdpack) running LSDj 9.4.2 on an emulated DMG, and from
a dense test song (about 1,040 register writes per second, 142.7 s).

## 1. Background: the step-based recording

lsdpack runs LSDj in Gambatte, loads a song through LSDj's menus, presses START and logs every
write to `$FF10-$FF3F`. LSDj 9.x runs its sound engine from the timer interrupt; lsdpack's `-t`
option (in the [M64GitHub fork](https://github.com/M64GitHub/lsdpack)) ends a step at each timer
interrupt. The log is compressed (repeats, a few LSDj-specific patterns) into a byte stream, and
`player.s` replays one step per call, all of a step's writes back to back, called from a timer
interrupt of the playing ROM at a fixed rate (lsdj-album used 65536 Hz / 182 = 360.1 Hz).

That model assumes a step's writes can be written at the start of the step without changing the
sound. With LSDj 9.x it is not true, for three reasons.

## 2. What a step-based replay loses

### 2.1 The wave reload

LSDj 9.x changes the wave channel's waveform (wave instruments, synth sounds, pulse-width
modulation built from waveforms) with this sequence. Cycles relative to the first wave RAM write:

| cycle | write | purpose |
|---|---|---|
| -28 | `NR51 = $BB` | wave channel off in the mixer |
| -12 | `NR30 = $00` | DAC off: wave RAM may be written |
| 0 … 256 | `$FF30-$FF3F` | the 16 bytes of the new waveform |
| +272 | `NR30 = $80` | DAC on |
| +292 | `NR33 = $E0` | frequency low byte: a dummy, very high pitch … |
| +312 | `NR34 = $87` | … high bits, and trigger |
| +336 | `NR51 = $FF` | mixer on |
| +364, +380 | `NR33`, `NR34` | the real pitch, 68 cycles after the trigger |

The wave channel only reloads its frequency timer when the current sample step runs out. A
trigger at frequency `$7E0` makes the first step last about 70 cycles, and the real pitch lands
just before it ends: the waveform starts at its first sample, at the real pitch, almost at once.

lsdpack's sample rule turns this sequence into `SAMPLE_START` (wave pointer, `NR34`, `NR33`) or
`SAMPLE_NEXT` (the next 16 bytes, same pitch). Its player:

- wrote `NR34` (trigger) before `NR33`, so the trigger used the previous note's low byte;
- in `SAMPLE_NEXT` wrote no `NR33` at all (the rule assumes nothing changed it since the last
  reload, true for drum kits, but LSDj 9.x writes the real pitch in between);
- wrote the real pitch about 380 cycles after the trigger (the next command in the loop).

With the stale low byte as dummy pitch and the late real pitch, the channel ran 0-8 samples (of
32) at a high rate before settling. Modelled from both write logs, the waveform's phase after a
reload was off by about one sample on average and up to eight, different on every reload.

### 2.2 Time inside a step

lsdpack stores which step a write belongs to, not when in the step it happened. LSDj processes
its channels one after another, and how long each takes depends on the song. A measure of how
tightly each channel's note triggers sit at one point of the step (the vector strength of the
trigger times modulo the step period; 1 = always the same point, 0 = anywhere):

| | PU1 | PU2 | NOI | WAV reloads |
|---|---|---|---|---|
| concentration | 0.96 | 0.55 | 0.46 | 0.41 |

So only PU1's writes sit at a fixed point; the others move around the step by up to most of its
2.8 ms. A step-based player writes them all at the step's start.

### 2.3 The step rate follows the tempo

The timer-interrupt rate of LSDj 9.x depends on the song's tempo. For the test song the steps
were 11,704 cycles apart: 182.875 timer steps on average, so LSDj alternates its timer reload
value. A player with a fixed rate (here 182 steps, 11,648 cycles) plays 0.5 % fast, and every
interval between two events is off by that much.

### 2.4 Why it is audible

A square channel keeps its duty position across note triggers. On the DMG (and in Gambatte's
`DutyUnit::nr4Change`) a trigger restarts the frequency timer but not the position in the
8-step duty cycle; only switching the APU off resets it. A pulse channel's phase therefore
depends on the exact time of everything that happened to it since the song started. The wave
channel, in contrast, restarts at sample 0 on every reload.

When a pulse channel and the wave channel play the same note (a unison bass, common in songs
converted from SID tunes), their phase relation decides the timbre. LSDj keeps it steady within a
note. Measured as PU2's duty phase (in cycles of its waveform) at successive wave reloads inside
one note:

| reload | LSDj | step-based player (with the reload fix of 2.1) |
|---|---|---|
| 1 | 0.683 | 0.369 |
| 2 | 0.690 | 0.386 |
| 3 | 0.698 | 0.104 |

In LSDj the relation drifts by a hundredth per reload; in the replay it jumps, about 14 times a
second, and the bass changes colour with every jump. Neither channel alone shows it; their mix
does. The wave reload order (2.1) alone accounts for part of it; fixing it (the lsdpack fork's
`player.s` now writes the reload in LSDj's order and fetches the real pitch ahead) left the
jumps from 2.2 and 2.3.

## 3. The solution

### 3.1 Recording: the raw log

`lsdpack -r -d -t -l SECONDS songs.gb` (the Makefile does this on copies) writes one file per
song, `songs-N.txt`, with every write and the cycles since the previous one:

    00000000 ff26=80
    0000015c ff25=11
    000001c0 ff25=33

Nothing is dropped or merged, and the cycle counts are exact. LSDj's step rate is in there
implicitly. This is the reference for everything below.

### 3.2 Packing: `tools/timedpack.py`

- **Blocks**: writes less than 200 cycles apart (LSDj's straight-line code, including its loops of
  soft-envelope writes about 124 cycles apart) are one block, written back to back.
- **Groups**: blocks less than 1,024 cycles apart are one group, played by one timer interrupt;
  later blocks in it get a `WAIT`. A group is due at its first write's time, rounded to 64 cycles.
- **Long gaps**: the time to the next group is one byte (1-255 steps, up to 16,320 cycles); longer
  gaps get empty groups.

The stream, per song in ROMX banks from bank 1, with a table `SongLocations` (bank, address) in
ROM0:

| token | meaning |
|---|---|
| `$80+n reg val …` | n register writes (`$FF00+reg`), n = 1-127 |
| `$00 d` | end of group; the next one is due d steps (of 64 cycles) after this one |
| `$01` | continue at `$4000` of the next bank |
| `$02` | end of song |
| `$03 wl wh m51 d33 d34 v51 r33 r34` | LSDj 9.x wave reload (2.1); waveform number w |
| `$04 n` | wait until the group is n steps old |
| `$05 reg n v1 … vn` | n writes to one register (soft-envelope runs), n = 2-255 |

The reload command is only used when the full sequence of 2.1 appears inside one block; the
waveforms are stored once (the test song: 1,965 reloads of 14 different waveforms). Totals for
the test song: 26,164 groups, 24,873 empty groups, 4,418 waits, 7,883 bursts (54,507 writes),
320 KB of stream, about 2.2 KB per second.

### 3.3 The scheduler

The timer runs at 65,536 Hz (`TAC = $06`), one step = 64 cycles, with `TMA = 0`. The invariant:
**while a group plays, TIMA counts the steps since that group was due.** When the timer overflows
at a group's due time, TIMA restarts at 0, so the invariant holds on entry. After the group,
`TpTick` subtracts the number of steps to the next group:

```asm
.end:                   ; the next group is due b steps after this one
    ld  a,[hl+]
    ld  b,a
    ...                 ; save the stream pointer
    di                  ; (album build only)
    ldh a,[$FF05]       ; TIMA: steps since this group was due
    ld  c,a
.sync:                  ; rewrite it right after it stepped
    ldh a,[$FF05]
    cp  c
    jr  z,.sync
    sub b               ; - steps to the next: < 0 = still to come
    ldh [$FF05],a       ; TIMA now counts from the next group's due time
    ei
    jp  nc,.group       ; due already: play it now
```

- If the next group is still to come (borrow), TIMA = 256 - remaining: it overflows exactly at
  the next group's due time, and the invariant holds again.
- If it is due already (no borrow), TIMA = how late it is, which is again "steps since due", and
  the group plays at once.

Lateness (another interrupt, a long group) therefore delays one group but never moves the
schedule: there is no accumulated error, and no step rate.

**The race.** TIMA is read, modified and written. If it steps between the read and the write, the
write loses that step, and every later group moves 64 cycles. Groups of the same length take the
same code path, so a fixed phase between the path and TIMA's steps loses a step on every one of
them; the first version drifted 0.43 s over 142 s this way. The `.sync` loop waits for TIMA to
step and rewrites it at once: the step is seen at most 28 cycles late (the loop is 7 M-cycles),
and the write follows 28 cycles after the read that saw it, 56 < 64. With interrupts off the wait
is at most one step.

**WAIT.** A block inside a group waits for its own time on the same clock:

```asm
.wait_for:              ; $04 n: until TIMA (steps since this group was due) >= n
    ld  a,[hl+]
    ld  b,a
    ldh a,[$FF05]
.wait:
    ld  c,a
    cp  b
    jr  nc,.tok         ; its time has come (or passed)
    ldh a,[$FF05]
    cp  c
    jr  nc,.wait        ; (TIMA ran over 255: very late, go on)
    jr  .tok
```

Because it reads TIMA instead of counting loop iterations, interrupts in between do not stretch
it. Waiting is cheaper than another interrupt for gaps up to about 1,000 cycles.

**The limit.** TIMA holds 256 steps (16,384 cycles). If a group becomes due and the player is more
than that late, TIMA overflows a second time while the first request is pending; the two merge
and 256 steps are lost. The player must keep up: see 4.

### 3.4 The wave reload

```asm
.reload:                ; $03 wl wh m51 d33 d34 v51 r33 r34
    ...                 ; NR51 = m51, NR30 = 0, 16 bytes of waveform to $FF30-$FF3F
    ld  a,[hl+]
    ld  [TpTmp],a       ; NR33: dummy pitch
    ld  a,[hl+]
    ld  b,a             ; NR34: dummy pitch + trigger
    ld  a,[hl+]
    ld  c,a             ; NR51
    ld  a,[hl+]
    ld  d,a             ; NR33: real pitch
    ld  a,[hl+]
    ld  e,a             ; NR34: real pitch
    ld  a,$80
    ldh [$FF1A],a       ; NR30 on
    di
    ld  a,[TpTmp]
    ldh [$FF1D],a
    ld  a,b
    ldh [$FF1E],a       ; trigger
    ld  a,c
    ldh [$FF25],a
    ld  a,d
    ldh [$FF1D],a
    ld  a,e
    ldh [$FF1E],a       ; real pitch, 12 M-cycles = 48 cycles after the trigger
    ei
```

All five values are loaded before the first of the five writes, so the trigger-to-real-pitch
time is fixed (48 cycles; LSDj: 68) and no interrupt can stretch it.

### 3.5 Bursts

LSDj's soft envelopes are runs of writes to one envelope register (DMG "zombie mode": each write
of `$08` raises the volume by one; `$09 $11 $18` lowers it by one). In the test song 381 of the
1,040 writes per second are such runs. A burst writes them in a tight loop
(`ld a,[hl+] / ldh [c],a / dec b / jr nz`, 32 cycles per write, LSDj takes about 124) and hands
them to the visualizer in one call. Their spacing does not change the result.

### 3.6 Songs

`TpPlaySong` (from the main program, interrupts off) points at the song, writes `NR52 = 0`
(LSDj starts each song from a powered-off APU, which also resets the duty positions), sets
`TMA = 0`, `TIMA = $FE` and starts the timer: the first group is due about two steps later.
At the end-of-song token the player starts the next song itself (`TpStartSong`); the UI notices
the change of `Song`.

## 4. In the album: sharing the CPU with raster effects

The album's scenes change scroll, palette and tile bank on many scanlines from the STAT
interrupt, which must not wait. So the timer interrupt (`main.s`) masks the timer in IE, enables
interrupts, calls `TpTick`, restores the UI's ROM bank (`hUiBank`) and unmasks the timer. Inside
`TpTick`, interrupts are off only for the `.sync` wait (at most about 30 M-cycles) and the five
reload writes (12 M-cycles).

Three things had to be right for the player to keep up:

- **The visualizer does not run in the interrupt.** It needs every write (`VizOnWrite` in `viz.s`:
  register copies, note triggers, zombie-mode volumes). Called per write from the timer interrupt,
  it made large groups take thousands of cycles; in dense passages the player fell behind by more
  than 256 steps and lost overflows (the drift came in jumps of 16,384 cycles). Now `TpTick` only
  queues where each non-empty group starts (`TpVizQ`, 64 entries), and the main loop replays the
  queued groups into the visualizer once per frame (`TpVizUpdate`). It sets `hUiBank` before every
  bank switch, so a timer interrupt in between maps the right bank back, and `hInTick` is a count,
  so neither the timer interrupt nor the replay ends the other's protection against the VBlank
  interrupt's level updates.
- **No interrupt windows inside the sync loop.** An earlier version let interrupts in between two
  TIMA reads. With a STAT interrupt on every line, the loop locked onto the line period (7.125
  timer steps) and could miss TIMA's step for many lines: a group of one write took 1,500 cycles.
- **Initialized state.** RAM is random at power-on. An uninitialized queue let the replay walk
  through cartridge RAM (`$FF` = "127 writes follow") as if it were music, calling `VizOnWrite`
  five times as often as there were writes. `TpPlaySong` clears the queue; the song change inside
  `TpTick` must not (the replay may be running).

## 5. Verification

**Write by write.** `tools/gbshot/gbshot ROM OUT FRAMES - [BUTTON:frame …] --writes=FILE` logs every
sound register write of the ROM with its cycle; `tools/gbshot/timing.py` compares it, song by song,
with LSDj's raw logs (`make timing` runs it for each scene). For the test song, in all five scenes:
every write identical to LSDj's, in order; drift (median offset in the last tenth minus the first
tenth) +20 cycles over 60 s; 98 % of the writes within -1,700 … +4,700 cycles of LSDj's times
(1st and 99th percentile, depending on the scene). The bare player without graphics
(`tools/timedtest.s`) stays within -1,000 … +500 over the whole song (bursts are written faster
than LSDj writes them, so the writes after one come early).

**Lateness.** `rgbasm -D TP_DEBUG` makes `TpTick` write TIMA (how late the group started) to the
unused sound register `$FF27`, which `--writes` records. In the heaviest raster scene 90 % of the
groups start within 8 steps, a few percent more than 2,000 cycles late, on the scanlines where the
STAT interrupt runs on every line (and around VBlank).

**Phase.** A Gambatte build that logs PU2's duty phase at every wave trigger: with the timed
player the sequence follows LSDj's, shifted by a constant (LSDj's own phase at song start depends
on when START is pressed), instead of random jumps.

**Sound.** The loudness contour (RMS per 10 ms) of a 20 s excerpt, correlated with LSDj's,
alignment searched in 1 ms steps (coarser alignment understates the match badly: 20 ms steps
gave 0.76 for a version that scores 0.974):

| | step-based player | with the reload fix | timed, bare | timed, album (scene 1) | timed, album (raster-heavy scene) |
|---|---|---|---|---|---|
| full mix | 0.584 | 0.580 | 0.982 | 0.974 | 0.977 |
| PU2 + wave | 0.502 | 0.491 | 0.943 | 0.904 | 0.913 |

Sample-by-sample differences are no use for this: two correct replays already differ, because
each channel's phase depends on cycle-exact timing.

**CPU.** Idle time per scene (`make prof`) with the timed player: 57 / 56 / 36 / 45 / 27 %; with
the step-based player it was 59 / 59 / 40 / 50 / 31 %.

## 6. Limits and next steps

- Inside a block the player writes a register every 44 cycles (LSDj: 16-28), so a trigger late
  in a block can be a few hundred cycles off; when a duty step boundary falls into that window,
  a pulse channel ends up one duty step (1/8 cycle) away from LSDj. The packer knows the player's
  cycle costs and could start such blocks earlier and wait before the trigger.
- Under heavy raster load some groups start late (section 5).
- The stream is larger than lsdpack's (about 2.2-2.6 KB per second instead of 1.2); empty groups
  for long gaps account for a sixth of it.
