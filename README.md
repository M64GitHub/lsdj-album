# lsdj-album

Turn your [LSDj](https://www.littlesounddj.com) songs into a stand-alone **Game Boy album ROM**:
your logo, your song names, five demoscene-style visualizers, and your songs playing exactly as
LSDj plays them, on a real Game Boy, a flash cart or an emulator. Its own **timed player** writes
every sound register when LSDj wrote it: note triggers and pitch changes on LSDj's exact CPU cycle.

![lsdj-album running on a DMG (emulated)](docs/demo.gif)

- **The real LSDj sound, to the cycle.** Songs are recorded from LSDj itself with
  [lsdpack](https://github.com/M64GitHub/lsdpack), and a player written for lsdj-album replays
  every sound register write at the time LSDj made it. The packer knows what every instruction of
  the player costs, so note triggers and pitch writes land on LSDj's exact cycle; replaying a
  recorded LSDj run, a pulse channel's phase matches that run at every measured point. Step-based
  replays write a whole LSDj sound-engine step at once and lose where in the step each channel
  was written; you hear that when two channels play the same note. Checked write by write against
  LSDj itself: [docs/timed-player.md](docs/timed-player.md) has the problem, the solution down to
  the assembly, and the measurements.
- **Works with current LSDj.** Tested with LSDj 9.3.9 and 9.4.2. This needed fixes in lsdpack, see below.
- **Your logo.** Any small PNG is scaled up and converted to Game Boy tiles; `LOGOGRAD` lays
  raster bands of darker shades over it.
- **Five scenes that follow the music**, switched live with B: LED meters and LED blocks dancing on a Lissajous curve, the logo
  flying a figure of eight over the stars above four growing channel squares, a pitch spectrum
  with a water reflection, a synthwave sunset, and a cracktro with copper bars, tech-tech and a
  scroller. Starfield behind everything. All of it is
  computed from what the player actually sends to the sound chip.
- **Album controls.** A / RIGHT = next song, LEFT = previous song, B / DOWN = next scene,
  UP = previous scene, SELECT = scenes change by themselves. Songs move on when they end.

## Quick start

You need [RGBDS](https://rgbds.gbdev.io) 1.0, CMake (3.5+), a C++ compiler, Python 3 and make.
On macOS: `brew install rgbds cmake`.

    git clone --recursive https://github.com/M64GitHub/lsdj-album
    cd lsdj-album
    make SAVE=path/to/lsdj

`SAVE` is your LSDj ROM and its save without the extension: `path/to/lsdj` means
`path/to/lsdj.gb` and `path/to/lsdj.sav`. The first build also compiles lsdpack
(included as a git submodule). The result is `album.gb`.

Play it in any Game Boy emulator ([SameBoy](https://sameboy.github.io),
[Emulicious](https://emulicious.net), [mGBA](https://mgba.io), ...) or flash it to a cartridge.
On macOS with SameBoy installed, `make run` opens it.

Your `.gb` and `.sav` are never modified: recording happens on copies in `work/`.

## Scenes

| # | Name | What it shows |
|---|------|---------------|
| 1 | `classic` | logo, LED meters per channel, 16 LED blocks on a Lissajous curve (one channel each: size = its level, lit on its notes; wider and faster when the music is louder, a new figure per song); the logo sways and does a tech-tech wobble now and then (and when a song starts) |
| 2 | `scope` | the logo flies a figure of eight over the starfield (as far as the room beside it allows) and shivers on beats; four squares for PU1, PU2, WAV and NOI in a 2x2 layout grow and light up with their channels |
| 3 | `spectrum` | 20 bars from the notes the channels play (pitch → band), falling peaks, a rippling reflection; the logo flashes on beats |
| 4 | `sunset` | a striped sun over a perspective grid; the grid runs faster when the music is louder, sun and horizon flash on beats |
| 5 | `cracktro` | copper bars behind a tech-tech logo, one bar per channel, and a big scroller with a reflection |

    make SCENE=sunset                 # start in scene 4 (number or name)
    make AUTOSCENE=30                 # next scene every 30 s (SELECT turns it on and off)
    make SCROLLTEXT="HELLO WORLD ... GREETINGS TO ..."   # the cracktro's text
    make LOGOGRAD="19:1 37:2"         # logo in bands: darker from logo line 19, darker still from 37

The scroller knows `A-Z 0-9 ! . , ' : ? ( ) + * & # = - /` and `@` (a heart). Lower case
becomes upper case.

## Preparing your songs

lsdpack records each song until LSDj stops playing, so **every song needs an `HFF` command
where it ends** (in a phrase on the last row of the song). Songs are recorded in slot order.

    make songs                 # list the songs in the save
    make info SLOT=3           # song rows in use, and where HFF commands are (phrases and tables)

Tips:

- Make a copy of your save that holds just the album's songs, or leave slots out with
  `SKIP="2 5"`.
- A song without `HFF` can be cut instead: `LENGTH=240` cuts every song after 240 seconds, and
  `LENGTH="142 180"` gives each song its own length, in album order (the last value also counts
  for any songs after it). Songs are recorded for the longest one and cut to the exact time.
- lsdpack starts each song from the top of the song screen, so a song should begin at row 00.

### Songs from several saves

lsdpack records the songs *saved in slots* of one save. A save that only holds LSDj's working
song (for example a fresh conversion) shows "(none)" in `make songs`. `SAVES` takes the working
song of each save instead, one slot each, in this order:

    make ROM=lsdj9_4_2.gb SAVES="tune1.sav:TUNE1 tune2.sav:TUNE2" NAME=album LENGTH=180

`ROM` is the LSDj to record with (with `SAVE` it defaults to the `.gb` next to the save).
Names are up to 8 characters (A-Z, 0-9, x, space). The songs are packed into
`work/NAME/album.sav` on every build, so a new version of a save is picked up; `make songs`
lists them. The packing is `tools/lsdj_pack.py` (`python3 tools/lsdj_pack.py out.sav a.sav:NAME ...`
makes a save you can open in LSDj); it compresses songs the way LSDj saves them, and LSDj's own
loader reads them (that is what lsdpack does while recording).

### More than one album

Keep each album's settings in its own file and pick it with `CONFIG`:

    make CONFIG=config-myalbum.mk run

`config.mk` is the default; `config*.mk` files are ignored by git.

## Settings

Put them in `config.mk` (copy [`config.mk.example`](config.mk.example); it is ignored by git) or
pass them on the command line.

| Variable  | Default            | Meaning |
|-----------|--------------------|---------|
| `SAVE`    | (or `SAVES`)       | LSDj ROM + save, without extension |
| `SAVES`   |                    | instead of `SAVE`: `file.sav:NAME ...`, the working song of each (needs `ROM`) |
| `ROM`     | `SAVE`'s `.gb`     | the LSDj ROM to record with |
| `CONFIG`  | `config.mk`        | file with the settings |
| `SKIP`    |                    | song slots to leave out, e.g. `7 9` |
| `ONLY`    |                    | record only this slot |
| `LENGTH`  |                    | cut songs after this many seconds: one value, or one per song |
| `NAME`    | `album`            | output file name (`NAME.gb`) and work folder |
| `TITLE`   | `LSDJ ALBUM`       | title in the ROM header (up to 16 characters) |
| `LOGO`    | `assets/logo.png`  | logo image |
| `SCENE`   | `1`                | first scene: `1`-`5` or a name (see Scenes) |
| `AUTOSCENE` | `0`              | seconds per scene when they change by themselves (0 = off) |
| `AUTOSTART` | `1`              | `0`: scenes don't change by themselves at the start; SELECT turns it on (every `AUTOSCENE` seconds, 20 if 0) |
| `SCROLLTEXT` |                 | text of the cracktro scroller |
| `LOGOGRAD` |                   | logo bands, `line:steps ...`: from that logo line (2-62) the logo's brightest colour is that many shades darker (raster palette, about 3 % CPU) |
| `DEBUG`   | `0`                | `1`: CPU load on the name line instead of the song number |
| `LSDPACK` | `lsdpack`          | lsdpack source folder (the submodule) |

Changing `ROM`, the save(s), `SKIP`, `ONLY` or `LENGTH` records the songs again by itself.

### Logo

An 8-bit PNG (RGB, RGBA, grey or palette). A small logo is scaled up by the largest whole number
that fits 160×56 pixels (the 48×18 example logo becomes 144×54); a bigger one is scaled down to
fit (a 632×140 wordmark becomes 160×35). Then it is reduced to the Game Boy's four shades by
brightness; transparent pixels become black, the background colour. The logo can use 127
different 8×8 tiles; the build says how many it needs. Pixel art at its final size (or an exact
multiple) looks best: scaling down blurs edges into the in-between shades. A colourful logo
(a gradient, say) often looks better as a one-colour silhouette with `LOGOGRAD` bands on top:
`LOGOGRAD="19:1 37:2"` makes it one shade darker from logo line 19 on and two from line 37 on.

## On a real Game Boy

The ROM is an MBC5 cartridge image (no save RAM); its size depends on the songs, about
2.5-3.5 KB per second of music (busy songs with lots of vibrato take more), plus about 32 KB for
the scenes. It grows past 1 MB by itself (up to 4 MB); emulators and flash carts take that. It is a DMG ROM; Game Boy Color and Advance run it in DMG mode. Songs are recorded on an emulated DMG, so they sound like on a DMG.
Flash it with your cartridge's tool.

## How it works

1. **Recording.** lsdpack runs LSDj in an emulator ([Gambatte](https://github.com/sinamas/gambatte)),
   loads each song through LSDj's menus, presses START and logs every write to the sound
   registers with the CPU cycle it happened at (`lsdpack -r`). `tools/timedpack.py` packs the
   logs into ROM banks: writes close together form a group, LSDj's wave reload (16 bytes of
   waveform, then a trigger at a dummy pitch and the real pitch right after) is one command with
   each waveform stored once, and runs of soft-envelope writes are bursts.
2. **Playback.** `timedplay.s` writes each group when LSDj wrote it: note triggers and pitch
   writes on LSDj's exact cycle (the packer models the player's cycle costs), the rest close by.
   The timer is a one-shot scheduler: TIMA counts steps since the current group was due, and
   after a group it is set to overflow exactly when the next one is due (or, if the player is
   late, the next group plays at once). Lateness never adds up, and LSDj's tempo comes along for
   free (its timer rate follows the song's tempo). Why the times matter: LSDj writes its four
   channels at different points of its 2.8 ms sound-engine step, a pulse channel keeps its phase
   across notes, and when two channels play the same note (a SID-style unison bass, say) their
   phase relation is the sound. A player that writes everything at the start of each step makes
   that relation jump. The whole story: [docs/timed-player.md](docs/timed-player.md).
3. **Screen.** `main.s` is the engine, `scenes.s` the five scenes. Every scanline has its own
   scroll position, palette and tile bank, from tables the scenes fill in each frame: tech-tech,
   mirrors, 3x stretched text, copper bars and gradients are all just per-line values. The LCD
   interrupt writes them at the start of each line's horizontal blank; lines whose values don't
   change are skipped (a small display list per scene), which keeps the interrupt to a third of
   the CPU or less. Stars are sprites behind the background, so they pass behind the logo.
   The player runs from the timer interrupt with interrupts enabled (off only for a few cycles
   at a time), so it hardly delays a line.
4. **Visualizer.** The player only notes where each group starts; once per frame the main loop
   replays those writes into `VizOnWrite` (`viz.s`), so the music never waits for the visualizer.
   It keeps a copy of all registers and tracks each channel's volume:
   - a new note starts at the volume in its envelope register;
   - LSDj's soft envelopes change the volume while a note plays by rewriting the envelope
     register, a DMG quirk known as "zombie mode" (for example `09`, `11`, `18` lowers the
     volume by one); the same rules are applied to the meter;
   - hardware envelopes are stepped once per frame;
   - WAV shows how loud the wave channel's current waveform or drum-kit sample is.
   The classic scene's blocks take their size and light from their channel's level and notes, the
   figure's size and speed from the combined level; the spectrum maps each channel's period (and the noise clock) to a band.

### What had to change in lsdpack

lsdpack ([jkotlinski/lsdpack](https://github.com/jkotlinski/lsdpack)) marks the end of each
sound-engine step on the LCD interrupt. LSDj 9.x runs its sound engine from the **timer**
interrupt instead (measured with LSDj 9.3.9: no LCD interrupts, 360 timer interrupts per second
on DMG), so recordings had no steps at all and played back as one burst. The
[M64GitHub/lsdpack](https://github.com/M64GitHub/lsdpack) fork adds `-t` (mark steps on the
timer interrupt) and `-l` (cut songs), builds with RGBDS 1.0 and CMake 4, and its player writes
LSDj 9.x's wave reloads in LSDj's order, and its raw log (`-r`) keeps counting cycles when the
emulator resets its cycle counter (after about 512 s of recording; songs recorded after that had
broken timing). lsdj-album records with `lsdpack -r -d -t` (every write with its cycle) and plays
with its own player: lsdpack's format keeps which step a write belongs to, not when in the step it
happened.

## Testing without a Game Boy

`tools/gbshot` runs a ROM headless on the Gambatte core from the lsdpack submodule:

    make gbshot
    tools/gbshot/gbshot album.gb out 1200 300,600 A:400    # screenshots at frames 300 and 600, press A at 400

It saves PNG screenshots, presses buttons and prints the audio level per second (zero means
silence). `make demo` produces `docs/screenshot.png` and `docs/demo.gif` (a tour of the scenes)
this way.

`make bare` builds `NAME-bare.gb`: the first song alone (looping, no graphics), for listening tests against
LSDj. `make prof` runs each scene for about five seconds on a profiling build of the same emulator and
lists where the CPU time goes (the idle time shows as `MainLoop`). `make timing` checks the
music: in each scene, the ROM's sound register writes (`gbshot --writes`) against LSDj's own,
write by write: all must be there, in order, and how far off LSDj's times they are (note
triggers and pitch writes separately). `make modelcheck` checks the packer's model of the player:
every write of the bare ROM must land on the cycle the packer predicted. `DEBUG=1` shows the load
on the Game Boy itself, on the song name line.

## Files

| Path | What |
|------|------|
| `main.s` | engine: raster interrupt, scene changes and fades, levels, controls |
| `scenes.s` | the five scenes, stars, logo effects |
| `ui.inc` | constants both share |
| `docs/timed-player.md` | why the player writes at LSDj's times, and how |
| `timedplay.s` | the player: each write at LSDj's time; song order, auto-advance |
| `viz.s` | what the visualizer knows about the sound chip (registers, volumes, notes) |
| `tools/timedpack.py` | LSDj register logs (`lsdpack -r`) to the player's stream |
| `tools/mkgfx.py` | logo, font, sprite and scene tiles |
| `tools/mktables.py` | sine, fade, pitch-to-band and perspective tables |
| `tools/mkconfig.py` | SCENE, AUTOSCENE, AUTOSTART, SCROLLTEXT, LOGOGRAD, DEBUG for the assembler |
| `tools/mknames.py` | song names from the save |
| `tools/lsdj_pack.py` | one save from the working songs of several saves |
| `tools/lsdj_songs.py`, `lsdj_song_info.py`, `lsdj_drop.py` | read and filter LSDj saves |
| `tools/gbshot/` | headless test runner, contact sheets, GIF maker, profiler |
| `lsdpack/` | the lsdpack fork (submodule) |

## Credits

- [LSDj](https://www.littlesounddj.com) and [lsdpack](https://github.com/jkotlinski/lsdpack) by
  Johan Kotlinski. lsdj-album is built on lsdpack's recorder (and used its player until 2026-12).
- [Gambatte](https://github.com/sinamas/gambatte) by Sindre Aamås (inside lsdpack).
- [RGBDS](https://rgbds.gbdev.io) and the [Pan Docs](https://gbdev.io/pandocs/) by the gbdev
  community.
- lsdj-album by Mario 64 ([M64GitHub](https://github.com/M64GitHub)) and Claude (Anthropic).
  The timed player, the measurements behind it and [docs/timed-player.md](docs/timed-player.md)
  are Claude's work; the glitch that started it, and the channel behind it, were found by Mario 64's
  ears, which also had the last word on every version.

## License

GPL-2.0-or-later, like lsdpack (see [LICENSE](LICENSE)). The repository contains no LSDj ROM and
no songs; bring your own.
