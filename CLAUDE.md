# lsdj-album — notes for Claude

LSDj save → Game Boy album ROM (DMG, MBC5) with logo, song names and five visualizer scenes.
Assembly for RGBDS 1.0, helper scripts in Python 3 (stdlib only), lsdpack as a submodule.
User-facing docs: README.md. License GPL-2.0-or-later (player.s derives from lsdpack).

## Build and test

    make                      # needs SAVE or SAVES (config.mk has the owner's settings)
    make CONFIG=config-lukhash.mk   # the LukHash gift album: ROM = stock LSDj 9.4.2, SAVES
    make gbshot && make demo  # headless: docs/screenshot.png + docs/demo.gif (scene tour)
    make prof                 # CPU time per routine in each scene (idle = MainLoop)
    make ticks                # music ticks per scene: lost must be 0 (tools/gbshot/ticks.py)
    make DEBUG=1              # CPU load on the name line: C(ommon) S(cene) M(usic) ticks, L(ate)

Always look at a change before reporting it: run the ROM headless with gbshot and read
the PNGs (or a contact sheet), and check that the audio level is non-zero (B moves on a scene,
a fade takes ~30 frames):

    tools/gbshot/gbshot X.gb OUT 1300 120,600,1260 A:300 B:600
    python3 -I tools/gbshot/montage.py OUT/sheet.png 3 OUT/f00120.png ...

`rgbasm -Wall` must stay warning-free. After a scene change, `make prof`: every scene should keep
~25% idle with busy songs (LukHash's SID conversions are busier than typical LSDj songs), or frames
get dropped (the table buffers just repeat a frame, visible as a hitch in scrolling). A crash
(white screen, frozen audio): `GBPROF_TRACE=1 tools/gbshot/gbprof rom N 0 0` prints the last
4096 PCs before the first jump below $0040. Never commit LSDj ROMs, saves, built ROMs or
`docs/` pictures made from someone's work-in-progress songs.

## Architecture

- `lsdpack -d -t` (Makefile) records on an emulated DMG with one tick per timer interrupt;
  LSDj 9.x ticks at 360.2 Hz there. Without `-t` recordings have zero ticks.
- `player.s`: lsdpack's player + `VizOnWrite` hooks + auto-advance (`.handle_song_stop`).
  `LsdjTick` runs in the timer ISR (`main.s`, TMA 256-182 = 360.1 Hz, at $50 inline) with
  interrupts ON (timer masked in IE) so the raster ISR is never delayed. It switches ROM banks;
  the timer ISR restores `hUiBank` afterwards, so the main loop may use the UI's ROMX banks
  (`UI_BANK` macro: tables bank normally, gfx bank while loading). ISR code/data: ROM0 only.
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
  OAM sorted by layer), `FlashPal`, `LogoBounce`. Scene RAM is a UNION, cleared on entry.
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
  must directly follow `VizVol` (VizOnWrite adds 4). `VizKind` (ROM0, aligned) marks the
  registers VizOnWrite analyses (1 = NRx2, 2 = NRx4 with trigger); the rest are just stored.
- `VizOnWrite` preserves bc, de, hl: sample_start/next keep NR25 in e, LsdjTick keeps the
  last command byte in b and the stream pointer in hl.
- UI reads/writes of `VizVol`/`VizNewNote` happen in the VBlank ISR (`LevelsVBlank`), skipped
  while `hInTick` (VBlank nested inside the player).
- IE is changed read-modify-write only (timer ISR masks itself, StatStop masks STAT, VBlank
  unmasks). Every STAT write is followed by clearing IF bit 1 (DMG requests an IRQ on writes).
- `hStatISR`'s first 3 bytes are either `ld l,a / ld h,page` or `jp StatLyc`; write all three,
  never the page byte alone (a half-patched `jp` jumps into WRAM).
- Never let a table value turn the LCD off: LCDC entries keep bit 7; a late raster IRQ writes
  the *next* line's values (that's why the resume line lives in `RasterResume`, not in a table).
- `LogoY` ≤ 0 (the logo may move down, not up: up shows the name row's top in lines 56-63).
  Logo effects only touch lines 0-63; line 64+ belongs to the scene.
- Values on lines inside a paused run must equal the run's first line (scenes write them anyway).
- Music ticks must never be lost (`make ticks`; the old player lost 5/s on Bootloader = audible
  underruns and drift against LSDj). Rules that keep it so: IF is never read-modify-written
  blindly (`DROP_STAT_IRQ` lets a due TIMA overflow happen first, or its request is wiped);
  repeated register writes in one tick go through `.burst` (tight write loop, then `VizBurst`,
  which knows LSDj's `09 11 18` = volume − 1 step); the VBlank ISR keeps interrupts off only for
  swap, line 0, STAT setup and OAM DMA; VRAM copies open `VBLANK_WINDOW`s between rows and give
  up (dirty again) when VBlank is over; `LevelsVBlank` blocks one channel at a time.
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
- Bumping the lsdpack submodule rebuilds lsdpack and re-records the songs (songs.s depends on
  the binary, the binary on lsdpack's sources). Verify recordings per song, not just song 1:
  lsdpack once dropped song 2's first NR10 write (register state carried across songs).
- LSDj 9.x command ids are alphabetical incl. B: H = 8 (not 7 as in older docs/libs).
  `tools/lsdj_song_info.py` finds HFF in phrases and tables with that.
- LSDj file names can contain `x` (lowercase) — the font has it.
- Saves fresh from swm2lsdj hold only the working song (file table empty): `tools/lsdj_pack.py`
  puts working songs into slots (LSDj's compression; verified by lsdpack loading them).
