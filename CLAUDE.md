# lsdj-album — notes for Claude

LSDj save → Game Boy album ROM (DMG, MBC5) with logo, song names and five visualizer scenes.
Assembly for RGBDS 1.0, helper scripts in Python 3 (stdlib only), lsdpack as a submodule.
User-facing docs: README.md. License GPL-2.0-or-later (like lsdpack, whose recorder we use).
The timed player, problem and solution down to the asm: docs/timed-player.md. Local A/B material
and notes: `abtest/` (git-ignored, may hold other people's songs).

## Build and test

    make                      # needs SAVE or SAVES (config.mk has the owner's settings)
    make CONFIG=config-other.mk     # another album's settings (config*.mk are git-ignored)
    make gbshot && make demo  # headless: docs/screenshot.png + docs/demo.gif (scene tour)
    make prof                 # CPU time per routine in each scene (idle = MainLoop)
    make drops SONG=2 SECS=140 # late frames (picture repeated) per scene; PEAKS=1: what they cost
    make timing               # each scene: ROM's writes vs LSDj's log: all identical, no drift
    make modelcheck           # bare ROM's writes on the M-cycles the packer's cycle model predicted
    make DEBUG=1              # CPU load on the name line: C(ommon) S(cene) M(usic) ticks, L(ate)

Always look at a change before reporting it: run the ROM headless with gbshot and read
the PNGs (or a contact sheet), and check that the audio level is non-zero (B moves on a scene,
a fade takes ~30 frames):

    tools/gbshot/gbshot X.gb OUT 1300 120,600,1260 A:300 B:600
    python3 -I tools/gbshot/montage.py OUT/sheet.png 3 OUT/f00120.png ...

`rgbasm -Wall` must stay warning-free. After a scene change, `make prof`: every scene should keep
~25% idle with busy songs (songs converted from SID tunes are busier than typical LSDj songs), or frames
get dropped (the table buffers just repeat a frame, visible as a hitch in scrolling). A crash
(white screen, frozen audio): `GBPROF_TRACE=1 tools/gbshot/gbprof rom N 0 0` prints the last
4096 PCs before the first jump below $0040. Never commit LSDj ROMs, saves, built ROMs or
`docs/` pictures made from someone's work-in-progress songs.

## Architecture

- Recording: `lsdpack -r -d -t` (Makefile, `work/NAME/raw/songs-N.txt`) logs every sound register
  write LSDj makes with its CPU cycle (4194304 Hz) on an emulated DMG. `tools/timedpack.py` packs
  the logs (`work/NAME/songs.asm`): blocks (gaps < 200 cycles, written back to back), groups (blocks
  < 1024 cycles apart: one timer IRQ, `WAIT n` between blocks), due times in 64-cycle steps, empty
  groups across gaps > 255 steps. Tokens: `$80+n` n writes, `$00 d` end of group (next in d steps),
  `$01` next bank, `$02` end of song, `$03` LSDj wave reload (wave stored once), `$04 n` wait until
  TIMA >= n, `$05 reg n vals` burst to one register, timed writes `$06 n d reg v1 v2` (pair, 44
  cycles apart), `$08` (pair, 16 apart), `$07 n d reg val` (single), reload `$03 wl wh m51 n d ...`
  (trigger timed). Timed = TIMA >= n (`TP_POLL`), then d + const M-cycles (`TP_DELAY`): every
  pitch write and trigger lands on LSDj's cycle. `class Model` simulates every path of TpTick
  (ENTRY 124 M, TIMA read phase Q = 6), picks each group's due step (first timed write 16 M
  early), merges groups that would overlap. `SongLocations` table (ROM0).
- `timedplay.s` (`-D TP_ALBUM` in the album; `tools/timedtest.s` is the bare test ROM without it):
  `TpTick` runs in the timer ISR (`main.s`, at $50 inline) with interrupts ON (timer masked in
  IE). Scheduler: TMA = 0, TIMA = steps since the current group was due; after a group,
  `TIMA -= steps to the next` (overflows when it's due; no carry = overdue: play it now). It
  switches ROM banks; the timer ISR restores `hUiBank` afterwards, so the main loop may use the
  UI's ROMX banks (`UI_BANK` macro: tables bank normally, gfx bank while loading). ISR code/data:
  ROM0 only. Song end: next song (`TpStartSong`), the UI sees `Song` change.
- Visualizer: `TpTick` queues each non-empty group's start (`TpVizQ`, 64 entries); the main loop
  calls `TpVizUpdate` once per frame, which replays the queued groups into `VizOnWrite`/`VizBurst`
  (`viz.s`). The music never waits for the visualizer (it used to: backlogs, lost overflows).
  Only NRx2 writes and triggers go through `VizOnWrite`, the rest is stored inline; a wave reload
  leaves its number and the wave is copied once per frame. At most `TP_VIZ_MAX` (8) groups per call,
  more only when the queue fills up: without that limit one late frame meant two frames of groups in
  the next pass, which was late again (dense songs, 6-7 groups a frame, ran at 30 fps for seconds,
  whatever a few saved cycles did). Near that tipping point one `make drops` run is luck: compare
  several start timings. `VizCatchUp` also runs while a scene loads (`VramCopy`/`VramFill`: every 256
  bytes), or the queue overflows.
- Raster engine (`main.s`): per scanline SCX/SCY/BGP/LCDC from 4 page-aligned tables, two
  buffers at $D000/$D400 (`T_SCX..T_LCDC` page offsets). Scenes write the back buffer; the VBlank
  ISR swaps when `hReady` is set (main loop waits for it to clear). The STAT ISR (mode-0 HBlank,
  vector reads LY, body in HRAM `hStatISR` with the page byte patched) writes line LY+1.
  Display list: `RasterStart` (LCDC page entry 255 per buffer) = first line with own values;
  earlier lines keep line 0 (an LYC interrupt on the line before switches to HBlank mode:
  `StatLyc`, which patches `hStatISR`'s first 3 bytes back). `LCDC_STOP` (bit 6) on a line ends
  a run; `RasterResume[line]` = next run's start or 0 (`StatStop`). Scenes declare static runs
  with `RasterPause`/`RasterStop` at init.
- Main loop: input, song change, `UpdateLevels` (Disp/Peak/Trig/Pulse/Energy/Beat), scene
  control (fade out → `EnterScene` loads tiles/map with LCD-safe `VramCopy`/`VramFill`/`VramPut`
  while black → fade in), scene update, `FinishFrame` (fade remap of BGP, line 144 = line 0).
  VBlank ISR: swap, OAM DMA, name line, scene VBlank copy (ROM0, short), STAT setup, envelopes.
- Scenes (`scenes.s`): `SceneTable` init/update/VBlank. Shared: `LogoRaster` (sway, tech-tech,
  LogoY, zoom; sets RasterStart 64 when the logo lines are uniform), stars (sprites behind BG,
  OAM sorted by layer), `FlashPal`, `LogoBounce`. CLASSIC's Lissajous blocks: OAM entries 24-39 after
  the 24 stars, sprite tiles `SPR_BOB` (block 1), x = `SinX16` page + `SinTab` page (amplitude <= 79);
  <= 6 blocks + 2 stars on a line (DMG shows 10). Scene RAM is a UNION, cleared on entry.
- VRAM: block 0 = black + logo (LCDC.4=1 on lines 0-63), block 1 = font, star sprites, then
  scene tiles (ids 128+), block 2 = black + scene tiles 1-127 (LCDC.4=0). Colour index 0 is
  black (BGP $1B) so sprites with priority show only on the background.
- Recording input: `SAVE` (ROM + .sav pair) or `ROM` + `SAVES` (working songs packed into
  `work/NAME/album.sav` by tools/lsdj_pack.py). `work/NAME/source.txt` (ROM, saves, SKIP,
  LENGTH) re-records when it changes; `logo.txt` does the same for the graphics.
- Generated per album in `work/NAME/`: `gfx_*.inc` (tools/mkgfx.py: logo ≤127 tiles, font,
  sprites, 5 scene tile sets, SunsetMap), `tables.inc` (tools/mktables.py), `config.inc`
  (tools/mkconfig.py, rewritten only on change), `names.asm`, `songs.s` (lsdpack).

## Invariants (break these and things fail silently)

- `VizRegs` is 256-byte aligned and indexed by register low byte ($10-$3F); `VizNewNote`
  must directly follow `VizVol` (VizOnWrite adds 4), `VizOn` follows it (adds 8): a channel is on
  from its trigger until DAC off or NR52 (first write of every song); NRx2 writes to one that is
  off do nothing (LSDj fades silent channels at a song's start: the meter showed a false level). `VizKind` (ROM0, aligned) marks the
  registers VizOnWrite analyses (1 = NRx2, 2 = NRx4 with trigger); the rest are just stored.
- `VizOnWrite` preserves bc, de, hl (`TpVizGroup` keeps the count in b and the stream in hl).
- UI reads/writes of `VizVol`/`VizNewNote` happen in the VBlank ISR (`LevelsVBlank`), skipped
  while `hInTick` > 0. It is a count: the timer ISR and the main loop's `TpVizUpdate` both
  increment/decrement it (a set/clear would let the nested one end the other's protection).
- `TpVizUpdate` sets `hUiBank` before every bank switch (a timer IRQ in between puts back that
  bank) and restores the UI's bank at the end. `TpPlaySong` resets the queue (RAM is random at
  power-on: garbage entries walked cartridge RAM as tokens, 5x the VizOnWrite calls); the song
  change inside `TpTick` uses `TpStartSong`, which must not touch the queue.
- The packer's `class Model` (tools/timedpack.py) counts every cycle of TpTick, TpVizQueue and
  the timer ISR up to the call: change one and change the model (`make modelcheck` must stay at
  all writes). Bare and album builds take the same cycles (TP_DI/TP_EI are `nop` in the bare one,
  its $50 vector is padded to TimerISR's length, TpVizQueue is constant time and runs in both).
- TIMA is rewritten only right after it stepped (`.sync`, interrupts off, <= ~30 M-cycles): a
  step between the read and the write is lost, and every later group with it (drift). A loop that
  lets IRQs in between two TIMA reads phase-locks with the STAT IRQ (7.125 steps per line) and
  can take thousands of cycles. TpTick must stay short (no VizOnWrite in the ISR): a backlog
  >= 256 steps makes TIMA wrap, the second overflow is lost (16384-cycle jumps in `make timing`).
- IE is changed read-modify-write only (timer ISR masks itself, StatStop masks STAT, VBlank
  unmasks). Every STAT write is followed by clearing IF bit 1 (DMG requests an IRQ on writes).
- `hStatISR`'s first 3 bytes are either `ld l,a / ld h,page` or `jp StatLyc`; write all three,
  never the page byte alone (a half-patched `jp` jumps into WRAM).
- Never let a table value turn the LCD off: LCDC entries keep bit 7; a late raster IRQ writes
  the *next* line's values (that's why the resume line lives in `RasterResume`, not in a table).
- `LogoY` ≤ 0 (the logo may move down, not up: up shows the name row's top in lines 56-63).
  Logo effects only touch lines 0-62 (`LOGO_LINES`); the switch to the scene is on line 63, black
  below the logo. The player holds interrupts off for up to ~50 M-cycles, so any raster line can come
  one line late: put changes on a line where that doesn't show (on line 64 the song name flickered).
- Values on lines inside a paused run must equal the run's first line (scenes write them anyway).
  `LCDC_STOP` + `RasterResume` go on two lines (a, a + 1): with one, a late interrupt skipped the stop
  and the raster ran on to the next one (up to 80 lines = a third of the frame: late frames at 50 % idle).
- No timer overflow may be lost (`make timing`: drift must stay ~0, writes all identical).
  Rules that keep it so: IF is never read-modify-written blindly (`DROP_STAT_IRQ` lets a due
  TIMA overflow happen first, or its request is wiped); the VBlank ISR keeps interrupts off only
  for swap, line 0, STAT setup and OAM DMA; VRAM copies open `VBLANK_WINDOW`s between rows and
  give up when VBlank is over and go on from there the next time (starting over, the last rows never
  came in dense songs), in pieces that are right on their own (a meter, a whole bar: rows tore them); `LevelsVBlank` blocks one channel at a time. Raster
  scenes still delay groups (scene 5: a few % > 2000 cycles, at LY 16-63 and 112-153).
- The VBlank ISR sets line 0's registers every frame, also when it doesn't swap (late frame):
  the raster may have stopped early with other values (CRACKTRO showed scroller tiles on line 0).
- Song count is link-time: `NUM_SONGS` = (SongLocationsEnd − SongLocations) / 4, and an
  ASSERT checks it equals the number of names (8 bytes each).
- VRAM copies use `inc e` within a row: rows must not cross a 256-byte page (true for the
  current layout; re-check if rows/columns move).
- RGBDS names: avoid `L`, `R`, `H`, `F`, `Dec`… (register/instruction clashes, also as FOR
  variables); character literals are `'x'`, strings in numeric context are deprecated.

## LSDj facts learned the hard way

- LSDj 9.3.9 soft envelopes are raw NRx2 writes using DMG zombie mode: `09,11,18` = −1,
  `08` = +1 (lsdpack's AMP_DEC rule does not catch them with `-d`). VizOnWrite applies the
  zombie rules: old pace 0 → +1, else old dir down → +2; dir flip → 16−v; & 15.
- lsdpack's emulator writes the .sav back on exit → the Makefile always works on copies.
- LSDj 9.x wave reload: NR51 mute, NR30=0, 16 wave bytes, NR30=$80, NR33=$E0, NR34=$87 (trigger at a
  dummy high pitch), NR51, then the real NR33/NR34 ~68 cycles after the trigger. timedpack's
  `$03` command replays exactly that (48 cycles; the lsdpack fork's player.s too). Any other order
  restarts the waveform out of phase: inaudible alone, but a pulse channel playing the same note
  turns it into an audible "error" (a PU2 + WAV unison bass).
- lsdpack's format loses the within-tick timing of writes (LSDj writes PU1 at a fixed point of its
  tick, PU2/NOI/WAV at varying points) and the tick rate (it follows the tempo: a test song on 9.4.2
  = 11704 cycles = 182.875 timer steps, 358.37 Hz). Square channels keep their duty position
  across triggers, so unisons drift in phase. That's why lsdj-album plays the raw log instead.
- LSDj is not cycle-reproducible: two runs of the same song differ by tens of cycles per trigger
  (and diverge in content after ~30 s). Phase/contour comparisons only mean something against the
  LSDj run that was replayed: take the write log and the phase log from the same run.
- Measuring audio: compare loudness contours (10 ms) with alignment found in <= 1 ms steps; 20 ms
  steps once turned 0.974 into 0.76. Sample-by-sample diffs are useless (channel phases differ).
- Bumping the lsdpack submodule rebuilds lsdpack and re-records the songs (raw/songs.stamp depends
  on the binary, the binary on lsdpack's sources). Verify recordings per song, not just song 1:
  lsdpack once dropped song 2's first NR10 write (register state carried across songs).
- LSDj 9.x command ids are alphabetical incl. B: H = 8 (not 7 as in older docs/libs).
  `tools/lsdj_song_info.py` finds HFF in phrases and tables with that.
- LSDj file names can contain `x` (lowercase) — the font has it.
- Saves fresh from swm2lsdj hold only the working song (file table empty): `tools/lsdj_pack.py`
  puts working songs into slots (LSDj's compression; verified by lsdpack loading them).
