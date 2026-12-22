; scenes.s - lsdj-album visualizer scenes (DMG)
; Copyright (C) 2026  Mario 64 (github.com/M64GitHub)
; SPDX-License-Identifier: GPL-2.0-or-later
; Part of lsdj-album: https://github.com/M64GitHub/lsdj-album
;
; Five scenes around the logo (lines 0-55) and the song name (lines 64-71).
; Each has Init (screen dark: tiles, map, fixed raster values in both table
; buffers), Update (every frame: the back table buffer, sprites, RAM buffers)
; and VBlank (ROM0, short: copies RAM buffers to VRAM).
;
;   1 CLASSIC   LED meters, LED blocks dancing on a Lissajous curve, stars; the logo
;               sways and does a tech-tech now and then (and on a new song)
;   2 SCOPE     a big waveform mirrored by the raster (SCY per line), smooth
;               scrolling, four squares that light up with the channels
;   3 SPECTRUM  20 bars from the pitches the channels play, falling peaks, a
;               rippling reflection; the logo stretches on beats
;   4 SUNSET    striped sun over a perspective grid that runs with the music
;   5 CRACKTRO  copper bars behind the logo (one per channel), tech-tech by
;               the music, a big 3x-tall scroller with a reflection
;
; Colour indices in tiles: 0 = black background (stars show through), 1 dark,
; 2 light, 3 bright. Palettes below are written as shades of index 0..3 with
; 3 = black, 0 = white.

INCLUDE "ui.inc"
INCLUDE "gfx_const.inc"
INCLUDE "config.inc"

DEF SCRN_ROW EQUS "SCRN + 32 *"     ; SCRN_ROW n = map row n

; palette byte from the shades of colour index 0, 1, 2, 3
MACRO PALDEF ; name, s0, s1, s2, s3
    DEF \1 EQU (\2) | (\3) << 2 | (\4) << 4 | (\5) << 6
ENDM
    PALDEF PAL_FLASH_1,    3, 1, 0, 0  ; logo flash
    PALDEF PAL_FLASH_2,    3, 2, 0, 0
    PALDEF PAL_BARS_0,     3, 2, 0, 0  ; spectrum: peaks white, bars white
    PALDEF PAL_BARS_1,     3, 2, 0, 1  ;   bars light
    PALDEF PAL_BARS_2,     3, 2, 0, 2  ;   bars dark
    PALDEF PAL_REFL,       3, 2, 2, 2  ;   reflection
    PALDEF PAL_REFL_DARK,  3, 3, 3, 3  ;   reflection, black line
    PALDEF PAL_SUN_1,      3, 2, 1, 1  ; sunset: sun light
    PALDEF PAL_SUN_GAP,    3, 2, 1, 3  ;   stripe through the sun
    PALDEF PAL_HORIZON,    1, 2, 1, 0
    PALDEF PAL_HORIZON_HI, 0, 2, 1, 0
    PALDEF PAL_FLOOR_FAR,  3, 2, 2, 0  ; grid lines dark near the horizon
    PALDEF PAL_TEXT_1,     3, 2, 1, 1  ; scroller: text light
    PALDEF PAL_TEXT_2,     3, 2, 1, 2  ;   text dark

; logo placement: map row 0, centred column; the raster centres it exactly
DEF LOGO_Y0   EQU (56 - LOGO_H * 8) / 2
DEF LOGO_SCX  EQU (-(((20 - LOGO_W) & 1) * 4)) & 255
DEF LOGO_SCY  EQU (-LOGO_Y0) & 255
DEF LOGO_ROOM EQU (160 - LOGO_PX_W) / 2    ; free pixels left and right
IF LOGO_ROOM > 8
    DEF SWAY_AMP EQU 8
ELSE
    DEF SWAY_AMP EQU LOGO_ROOM
ENDC

; fill lines: hl = table entry, a = value (call Fill144End - n)
MACRO FILL
    call Fill144End - (\1)
ENDM

SECTION "scenes", ROM0

; ===========================================================================
; Shared helpers

Fill144:
    REPT 144
        ld  [hl+],a
    ENDR
Fill144End::
    ret

; copy bc bytes from de into both raster buffers at hl = page * 256 + line
StaticLines:
    push bc
    push de
    push hl
    ld  a,h
    add HIGH(RASTER_A)
    ld  h,a
    call MemCopy
    pop hl
    pop de
    pop bc
    ld  a,h
    add HIGH(RASTER_B)
    ld  h,a
    jp  MemCopy

; fill b lines of both raster buffers at hl = page * 256 + line with a
StaticFill:
    ld  c,a
    push bc
    push hl
    ld  a,h
    add HIGH(RASTER_A)
    ld  h,a
.a
    ld  a,c
    ld  [hl+],a
    dec b
    jr  nz,.a
    pop hl
    pop bc
    ld  a,h
    add HIGH(RASTER_B)
    ld  h,a
.b
    ld  a,c
    ld  [hl+],a
    dec b
    jr  nz,.b
    ret

; The raster interrupt as a display list (both buffers): line a's values hold
; until line b, where per-line updates start again (RasterPause; b > a + 1),
; or until the end of the frame (RasterStop). Line a + 1 stops it too: when the
; music holds interrupts off at the wrong moment, line a's interrupt comes a
; line late and its stop was skipped (the raster went on to the next stop, up
; to 80 lines = a third of the frame)
RasterStop:
    ld  b,0
RasterPause:
    ld  l,a
    call .line
    inc l
.line
    ld  h,HIGH(RasterResume)
    ld  [hl],b
    ld  h,HIGH(RASTER_A) + T_LCDC
    set 6,[hl]                  ; LCDC_STOP
    ld  h,HIGH(RASTER_B) + T_LCDC
    set 6,[hl]
    ret

; b bytes from de to VRAM at hl (screen on)
VramText:
    ld  a,[de]
    inc de
    call VramPut
    inc hl
    dec b
    jr  nz,VramText
    ret

; --- logo -------------------------------------------------------------------
; Back buffer SCX/SCY for lines 0-62 from LogoX (sway), LogoWob/WobPhase/
; WobStep (tech-tech: a sine across the lines), LogoY (SCY offset, <= 0: the
; logo moves down; up would show the song name's rows) and LogoZoom
; (vertical stretch 0-7). Without tech-tech or zoom all logo lines are alike:
; the raster interrupt can start at line 64 (RasterStart; a scene with other
; per-line effects up there sets it to 1 afterwards).
LogoRaster:
    ld  a,[LogoWob]
    ld  b,a
    ld  a,[LogoZoom]
    or  b
    ld  a,1
    jr  nz,.start
    ld  a,LOGO_LINES
.start
    ld  [RasterStart],a
    BACK T_SCX, 0
    ld  a,[LogoX]
    add LOGO_SCX
    ld  c,a
    ld  a,[LogoWob]
    and a
    jr  nz,.wobble
    ld  a,c
    FILL LOGO_LINES
    jp  .scy
.wobble
    add HIGH(SinTab)
    ld  d,a
    ld  a,[LogoWobPhase]
    ld  e,a
    ld  a,[LogoWobStep]
    ld  b,a
    REPT LOGO_LINES
        ld  a,[de]
        add c
        ld  [hl+],a
        ld  a,e
        add b
        ld  e,a
    ENDR
.scy
    BACK T_SCY, 0
    ld  a,[LogoY]
    add LOGO_SCY
    ld  c,a
    ld  a,[LogoZoom]
    and a
    jr  nz,.zoom
    ld  a,c                     ; this buffer has it already? (line 0 differs
    cp  [hl]                    ; from it after a zoom too)
    ret z
    FILL LOGO_LINES
    ret
.zoom
    add HIGH(ZoomTab)
    ld  d,a
    ld  e,0
    REPT LOGO_LINES
        ld  a,[de]
        add c
        ld  [hl+],a
        inc e
    ENDR
    ret

; LogoX = slow sine sway inside the free room left and right of the logo
LogoSway:
    ld  hl,SwayPhase
    inc [hl]
    ld  l,[hl]
    ld  h,HIGH(SinTab) + SWAY_AMP
    ld  a,[hl]
    ld  [LogoX],a
    ret

; --- stars --------------------------------------------------------------------
; Sprites behind the background, in shadow OAM entries 0..count-1. Four layers
; (far ... fast) move left at 1/4, 1/2, 1 and 2 pixels per frame; a beat
; speeds them up for a moment. The layer is the tile (SPR_STAR + layer).

; a = count (multiple of 4, <= MAX_STARS), b = first line, c = number of lines.
; Star i gets line first + i * lines / count and layer i % 4; OAM holds the
; stars sorted by layer (layer * count / 4 + i / 4), so neighbouring lines
; have different speeds and the update can move a layer at a time.
StarsInit:
    ld  [StarCount],a
    and a
    ret z
    ld  e,a                     ; e = count
    xor a
    ld  [StarAcc],a
    ld  [StarIdx],a
    ld  d,a                     ; d = line offset
.star
    ld  a,e                     ; hl = ShadowOAM + 4 * (layer * count / 4 + i / 4)
    srl a
    srl a
    ld  l,a
    ld  a,[StarIdx]
    and 3
    ld  h,a
    xor a
.mul
    dec h
    jr  z,.mul_done
    bit 7,h
    jr  nz,.mul_zero
    add l
    jr  .mul
.mul_zero
    xor a
    jr  .slot
.mul_done
    add l
.slot
    ld  l,a                     ; layer * count / 4 (0 for layer 0)
    ld  a,[StarIdx]
    and 3
    jr  nz,.slot_ok
    ld  l,0
.slot_ok
    ld  a,[StarIdx]
    srl a
    srl a
    add l
    add a
    add a
    ld  l,a
    ld  h,HIGH(ShadowOAM)
    ld  a,b                     ; OAM Y: the star pixel is row 3 of the tile
    add d
    add 16 - 3
    ld  [hl+],a
    call Random
    ld  [hl+],a                 ; X
    ld  a,[StarIdx]
    and 3
    add SPR_STAR
    ld  [hl+],a                 ; tile = layer
    ld  a,$80                   ; behind the background, OBP0
    ld  [hl],a
    ld  a,[StarAcc]             ; next line
    add c
.spread
    cp  e
    jr  c,.spread_done
    sub e
    inc d
    jr  .spread
.spread_done
    ld  [StarAcc],a
    ld  a,[StarIdx]
    inc a
    ld  [StarIdx],a
    cp  e
    jr  nz,.star
    ret

StarsUpdate:
    ld  a,[StarCount]
    and a
    ret z
    srl a
    srl a
    ld  e,a                     ; e = stars per layer
    ; this frame's step per layer
    ld  a,[Beat]
    and a
    jr  z,.no_beat
    ld  a,12
    ld  [StarBoost],a
.no_beat
    ld  a,[Frame]
    ld  c,a
    and 3
    ld  a,0
    jr  nz,.l0
    inc a
.l0
    ldh [hStarStep + 0],a
    ld  a,c
    and 1
    ld  a,0
    jr  nz,.l1
    inc a
.l1
    ldh [hStarStep + 1],a
    ld  a,1
    ldh [hStarStep + 2],a
    inc a
    ldh [hStarStep + 3],a
    ld  a,[StarBoost]
    and a
    jr  z,.move
    dec a
    ld  [StarBoost],a
    ld  hl,hStarStep            ; boost: every layer +1
    REPT 4
        inc [hl]
        inc l
    ENDR
.move
    ld  hl,ShadowOAM + 1        ; X of the first star
    FOR LAYER, 4
        ldh a,[hStarStep + LAYER]
        ld  c,a
        ld  b,e
.layer\@:
        ld  a,[hl]
        sub c
        ld  [hl],a
        ld  a,l
        add 4
        ld  l,a
        dec b
        jr  nz,.layer\@
    ENDR
    ret

; ===========================================================================
; 1 CLASSIC: logo, LED meters, and LED blocks that dance on a Lissajous
; curve in the band between the song name and the meters (lines 72-111)

DEF METER_ROW EQU 14            ; 4 rows: PU1 PU2 WAV NOI
DEF LABEL_COL EQU 1
DEF METER_COL EQU 4
DEF SEGS      EQU 15            ; one segment per volume step
DEF BOB_STARS EQU 24            ; stars first in OAM, then the blocks
DEF BOBS      EQU 16            ; blocks on the curve (<= 6 on a line, + 2 stars)
DEF BOB_CX    EQU 80            ; centre of the figure (screen pixels)
DEF BOB_CY    EQU 92
DEF BOB_DIM   EQU $10           ; OAM attribute: OBP1, in front of the background
    PALDEF PAL_BOB_DIM, 3, 2, 2, 1  ; a block between its channel's notes

ClassicInit::
    ld  de,GfxClassic
    call LoadTiles
    ld  de,Labels
    ld  hl,SCRN_ROW METER_ROW + LABEL_COL
    ld  c,4
.label_row
    ld  b,3
    call VramText
    push de
    ld  de,32 - 3
    add hl,de
    pop de
    dec c
    jr  nz,.label_row
    call RenderMeters
    ld  a,1
    ld  [MetersDirty],a
    ld  a,PAL_BOB_DIM           ; OBP1; the figure unfolds from the centre
    ld  [ObpBase1],a            ; (scene RAM cleared: amplitudes 0)
    ld  a,LOGO_LINES            ; nothing changes below the logo
    call RasterStop
    ld  a,BOB_STARS
    ld  bc,104                  ; lines 0-103: not behind the meters
    jp  StarsInit

ClassicUpdate::
    call LogoSway
    call TechBurst
    call LogoRaster
    BACK T_BGP, 0
    ld  a,PAL_NORMAL
    FILL 144
    call BobsUpdate
    ld  a,[Frame]               ; meters on odd frames
    and 1
    jp  z,StarsUpdate
    call RenderMeters
    ld  a,1
    ld  [MetersDirty],a
    jp  StarsUpdate

; a row at a time; a music tick may run in between (VBLANK_WINDOW), and if
; VBlank is over then, the next copy goes on with the next row (starting over,
; the last row never came in dense songs)
ClassicVBlank::
    ld  a,[MetersDirty]
    and a
    ret z
    xor a
    ld  [MetersDirty],a
    ld  c,4
.row
    ld  a,[MeterRow]
    ld  e,a
    inc a
    and 3
    ld  [MeterRow],a
    ASSERT SEGS == 15
    ld  a,e                     ; hl = MeterBuf + 15 * row
    swap a
    sub e
    add LOW(MeterBuf)
    ld  l,a
    adc HIGH(MeterBuf)
    sub l
    ld  h,a
    ld  a,e                     ; de = the row's first segment in the map
    swap a
    add a
    add LOW(SCRN_ROW METER_ROW + METER_COL)
    ld  e,a
    adc HIGH(SCRN_ROW METER_ROW + METER_COL)
    sub e
    ld  d,a
    REPT SEGS
        ld  a,[hl+]
        ld  [de],a
        inc e
    ENDR
    dec c
    ret z
    VBLANK_WINDOW .meters_later
    jr  .row
.meters_later
    ld  a,1
    ld  [MetersDirty],a
    ret

; Tech-tech burst every ~12 s and when a new song starts: LogoWob rises to 10
; and falls back over 2 s
TechBurst:
    ld  a,[SongChanged]
    and a
    jr  z,.no_song
    xor a
    ld  [SongChanged],a
    ld  a,128
    ld  [BurstT],a
.no_song
    ld  a,[BurstT]
    and a
    jr  nz,.active
    ld  a,[Frame]
    and 3
    jr  nz,.idle
    ld  hl,BurstWait
    inc [hl]
    ld  a,[hl]
    cp  180
    jr  c,.idle
    ld  [hl],0
    ld  a,128
.active
    dec a
    ld  [BurstT],a              ; 127 .. 0
    ld  b,a
    srl a
    srl a
    ld  c,a                     ; c = t / 4
    ld  a,127
    sub b
    srl a
    srl a                       ; (127 - t) / 4
    cp  c
    jr  c,.min
    ld  a,c
.min
    cp  10
    jr  c,.amp
    ld  a,10
.amp
    ld  [LogoWob],a
    ld  hl,LogoWobPhase
    ld  a,[hl]
    add 5
    ld  [hl],a
    ld  a,7
    ld  [LogoWobStep],a
    ret
.idle
    xor a
    ld  [LogoWob],a
    ret

; Lissajous blocks: BOBS LED blocks spaced evenly along the curve
; x = sin(a * s + m), y = sin(b * s). They travel along it (s) while its shape
; morphs (m). Block i belongs to channel i & 3: its size follows the channel's
; level, it is lit while the channel's last note fades (OBP0) and dim
; otherwise (OBP1). Louder music widens the figure and speeds it up, a beat
; kicks it along. a:b changes with the song (BobRatios).
BobsUpdate:
    ld  a,[Energy]              ; size: x 32..77 (<= 79), y 6..14 px, eased 1 px a frame
    ld  b,a
    srl a
    srl a
    ld  c,a
    ld  a,b
    srl a
    add c
    add 32                      ; 32 + 3 * energy / 4
    ld  hl,BobAmpX
    call EaseTo
    ld  a,b
    srl a
    srl a
    srl a
    ld  c,a
    srl a
    srl a
    add c
    add 6                       ; 6 + 5 * energy / 32
    ld  hl,BobAmpY
    call EaseTo

    ld  a,[Beat]
    and a
    jr  z,.no_beat
    ld  a,24
    ld  [BobKick],a
.no_beat
    ld  a,[Energy]              ; speed along the curve (1/256 of a place a
    ld  l,a                     ; frame): 96 + 4 * energy + 8 * kick
    ld  h,0
    add hl,hl
    add hl,hl
    ld  de,96
    add hl,de
    ld  a,[BobKick]
    and a
    jr  z,.move
    dec a
    ld  [BobKick],a
    ld  e,a
    ld  d,0
    REPT 3
        sla e
        rl  d
    ENDR
    add hl,de
.move
    ld  a,[BobT]
    add l
    ld  [BobT],a
    ld  a,[BobT + 1]
    adc h
    ld  [BobT + 1],a
    ld  hl,BobM                 ; the shape morphs slowly
    ld  a,[hl]
    add 80
    ld  [hl+],a
    jr  nc,.ratio
    inc [hl]
.ratio
    ld  a,[Song]                ; this song's frequencies
    and 3
    add a
    add LOW(BobRatios)
    ld  l,a
    adc HIGH(BobRatios)
    sub l
    ld  h,a
    ld  a,[hl+]
    ld  [BobA],a
    ld  a,[hl]
    ld  [BobB],a

    FOR CH, 4                   ; per channel: size from its level, lit while
        ld  a,[Disp + CH]       ; its last note is still loud
        ld  b,SPR_BOB           ; level 0-4: small, 5-9: medium, 10-15: big
        cp  5
        jr  c,.size\@
        inc b
        cp  10
        jr  c,.size\@
        inc b
.size\@:
        ld  a,[Pulse + CH]
        cp  5
        ld  a,BOB_DIM
        jr  c,.dim\@
        xor a
.dim\@:
        FOR I, CH, BOBS, 4      ; blocks CH, CH + 4, ...
            ld  [ShadowOAM + (BOB_STARS + I) * 4 + 3],a
        ENDR
        ld  a,b
        FOR I, CH, BOBS, 4
            ld  [ShadowOAM + (BOB_STARS + I) * 4 + 2],a
        ENDR
    ENDR

    ld  a,[BobT + 1]            ; y of block i: SinTab page BobAmpY at
    ld  b,a                     ; b * (T + i * 256 / BOBS)
    ld  a,[BobB]
    ld  d,a
    call TimesB
    ld  c,a
    ld  a,[BobB]
    swap a
    ld  b,a                     ; step between blocks: 16 * b
    ld  a,[BobAmpY]
    add HIGH(SinTab)
    ld  h,a
    FOR I, BOBS
        ld  l,c
        ld  a,[hl]
        add BOB_CY + 16 - 3     ; OAM Y: the block's centre is row 3
        ld  [ShadowOAM + (BOB_STARS + I) * 4],a
        IF I < BOBS - 1
            ld  a,c
            add b
            ld  c,a
        ENDC
    ENDR

    ld  a,[BobT + 1]            ; x of block i: BobAmpX * sin(a * (T + i *
    ld  b,a                     ; 256 / BOBS) + M), as SinX16 page amp / 16
    ld  a,[BobA]                ; + SinTab page amp & 15
    ld  d,a
    call TimesB
    ld  b,a
    ld  a,[BobM + 1]
    add b
    ld  c,a
    ld  a,[BobA]
    swap a
    ld  b,a                     ; step between blocks: 16 * a
    ld  a,[BobAmpX]
    ld  e,a
    swap a
    and 15
    add HIGH(SinX16)
    ld  d,a
    ld  a,e
    and 15
    add HIGH(SinTab)
    ld  e,a
    FOR I, BOBS
        ld  l,c
        ld  h,d
        ld  a,[hl]
        ld  h,e
        add [hl]
        add BOB_CX + 8 - 3      ; OAM X: the block's centre is column 3
        ld  [ShadowOAM + (BOB_STARS + I) * 4 + 1],a
        IF I < BOBS - 1
            ld  a,c
            add b
            ld  c,a
        ENDC
    ENDR
    ret

; a = b * d (d = 1..3), mod 256
TimesB:
    xor a
.add
    add b
    dec d
    jr  nz,.add
    ret

; [hl] one step toward a
EaseTo:
    cp  [hl]
    ret z
    jr  c,.down
    inc [hl]
    ret
.down
    dec [hl]
    ret

; LED meters: lit up to the level, peak segment lighter
RenderMeters:
    ld  hl,MeterBuf
    FOR CH, 4
        ld  a,[Disp + CH]
        ld  b,a
        ld  a,[Peak + CH]
        ld  c,a
        ld  e,1
.seg\@:
        ld  a,b
        cp  e
        ld  a,SEG_ON
        jr  nc,.put\@           ; level >= segment
        ld  a,c
        cp  e
        ld  a,SEG_PEAK
        jr  z,.put\@
        ld  a,SEG_OFF
.put\@:
        ld  [hl+],a
        inc e
        ld  a,e
        cp  SEGS + 1
        jr  c,.seg\@
    ENDR
    ret

Labels:
    db  "PU1", "PU2", "WAV", "NOI"

BobRatios:                      ; x:y frequencies of the Lissajous curve, by song
    db  1, 2,  3, 2,  1, 3,  2, 3

; ===========================================================================
; 2 SCOPE: the logo on a figure of eight over the starfield, four channel
; squares in a 2x2 layout that grow as they light up
;
; The logo swings sideways over the free room left and right of it (up to
; 40 px) and up and down over the 8 lines below it, twice as fast: a figure of
; eight. Beats make it shiver (a short tech-tech). Squares: map rows 10-11
; (PU1, PU2) and 14-15 (WAV, NOI), 2x2 tiles each; labels under them in rows
; 12 and 16, centred with SCX = -4 on those lines.

DEF SQ_ROW1 EQU 10
DEF SQ_ROW2 EQU 14
IF LOGO_ROOM > 44                       ; sideways amplitude: the room, 4 px off the edge
    DEF SCOPE_R EQU 40
ELIF LOGO_ROOM > 4
    DEF SCOPE_R EQU LOGO_ROOM - 4
ELSE
    DEF SCOPE_R EQU 0
ENDC
IF SCOPE_R > 30                         ; as a sum of SinTab pages (0-15 px each)
    DEF SWAY_A1 EQU 15
    DEF SWAY_A2 EQU 15
    DEF SWAY_A3 EQU SCOPE_R - 30
ELIF SCOPE_R > 15
    DEF SWAY_A1 EQU 15
    DEF SWAY_A2 EQU SCOPE_R - 15
    DEF SWAY_A3 EQU 0
ELSE
    DEF SWAY_A1 EQU SCOPE_R
    DEF SWAY_A2 EQU 0
    DEF SWAY_A3 EQU 0
ENDC

ScopeInit::
    ld  de,GfxScope
    call LoadTiles
    ld  de,ScopeLabels1
    ld  hl,SCRN_ROW (SQ_ROW1 + 2) + 3
    ld  b,ScopeLabels2 - ScopeLabels1
    call VramText
    ld  de,ScopeLabels2
    ld  hl,SCRN_ROW (SQ_ROW2 + 2) + 3
    ld  b,ScopeLabelsEnd - ScopeLabels2
    call VramText
    ld  hl,T_SCX * 256 + (SQ_ROW1 + 2) * 8 - 1
    ld  b,9
    ld  a,-4 & 255
    call StaticFill
    ld  hl,T_SCX * 256 + (SQ_ROW2 + 2) * 8 - 1
    ld  b,9
    ld  a,-4 & 255
    call StaticFill
    ld  a,LOGO_LINES            ; display list: 63, labels 95-103, 104, labels 127-135, 136
    ld  b,(SQ_ROW1 + 2) * 8 - 1 ; (from the black line above them, see LOGO_LINES)
    call RasterPause
    ld  a,(SQ_ROW1 + 2) * 8 - 1
    ld  b,(SQ_ROW1 + 3) * 8
    call RasterPause
    ld  a,(SQ_ROW1 + 3) * 8
    ld  b,(SQ_ROW2 + 2) * 8 - 1
    call RasterPause
    ld  a,(SQ_ROW2 + 2) * 8 - 1
    ld  b,(SQ_ROW2 + 3) * 8
    call RasterPause
    ld  a,(SQ_ROW2 + 3) * 8
    call RasterStop
    ld  a,SCOPE_SQ              ; the squares at level 0 (drawn in VBlank)
    ld  hl,SqBuf
    REPT 4
        ld  [hl+],a
    ENDR
    ld  a,1
    ld  [SqDirty],a
    ld  a,28
    ld  bc,144
    jp  StarsInit

ScopeUpdate::
    call ScopeSway
    call LogoRaster
    BACK T_BGP, 0
    ld  a,PAL_NORMAL
    FILL 144
    call ScopeSquares
    jp  StarsUpdate

; the logo on a figure of eight: sideways over the free room, up and down over
; the 8 lines below it twice as fast; a tech-tech shiver after a beat
ScopeSway:
    ld  hl,SwayPhase
    inc [hl]
    ld  e,[hl]
    ld  d,HIGH(SinTab) + SWAY_A1
    ld  a,[de]
    IF SWAY_A2
        ld  b,a
        ld  d,HIGH(SinTab) + SWAY_A2
        ld  a,[de]
        add b
    ENDC
    IF SWAY_A3
        ld  b,a
        ld  d,HIGH(SinTab) + SWAY_A3
        ld  a,[de]
        add b
    ENDC
    ld  [LogoX],a
    ld  a,e
    add a
    add 64                      ; (a quarter turn ahead: the crossing in the middle)
    ld  e,a
    ld  d,HIGH(SinTab) + 4
    ld  a,[de]
    sub 4
    ld  [LogoY],a               ; -8..0: the logo may only move down
    ld  a,[Beat]
    and a
    jr  z,.decay
    ld  a,15
    ld  [WobT],a
.decay
    ld  a,[WobT]
    and a
    jr  z,.wob
    dec a
    ld  [WobT],a
.wob
    srl a
    srl a
    ld  [LogoWob],a             ; 3..0 px, fading
    ld  hl,LogoWobPhase
    ld  a,[hl]
    add 11
    ld  [hl],a
    ld  a,6
    ld  [LogoWobStep],a
    ret

; SqBuf: each channel's first square tile, from its level (Disp)
ScopeSquares:
    ld  hl,Disp
    ld  de,SqBuf
    REPT 4
        ld  a,[hl+]
        push hl
        ld  hl,SqLevel
        add l
        ld  l,a
        adc h
        sub l
        ld  h,a
        ld  a,[hl]
        pop hl
        ld  [de],a
        inc de
    ENDR
    ld  a,1
    ld  [SqDirty],a
    ret

; a = palette for the logo lines: brighter for a moment after a beat
FlashPal:
    ld  a,[Beat]
    and a
    jr  z,.no_beat
    ld  a,6
    ld  [FlashT],a
.no_beat
    ld  a,[FlashT]
    and a
    ld  a,PAL_NORMAL
    ret z
    ld  hl,FlashT
    dec [hl]
    ld  a,[hl]
    cp  3
    ld  a,PAL_FLASH_1
    ret nc
    ld  a,PAL_FLASH_2
    ret

ScopeVBlank::
    ld  a,[SqDirty]
    and a
    ret z
    xor a
    ld  [SqDirty],a
    ld  hl,SqBuf
    FOR CH, 4
        DEF SQ_AT = SCRN_ROW (SQ_ROW1 + (CH / 2) * (SQ_ROW2 - SQ_ROW1)) + 4 + (CH % 2) * 10
        ld  a,[hl+]
        ld  [SQ_AT],a
        inc a
        ld  [SQ_AT + 1],a
        inc a
        ld  [SQ_AT + 32],a
        inc a
        ld  [SQ_AT + 33],a
        PURGE SQ_AT
    ENDR
    ret

ScopeLabels1:                   ; under the squares (cols 3-5 and 13-15, SCX -4)
    db  "PU1       PU2"
ScopeLabels2:
    db  "WAV       NOI"
ScopeLabelsEnd:

SqLevel:                        ; level 0..15 -> the square's first tile (6 sizes)
    FOR V, 16
        db  SCOPE_SQ + (V + 2) / 3 * 4
    ENDR

; ===========================================================================
; 3 SPECTRUM: bars from the notes the channels play
;
; Each channel lights the band of its pitch (PU1, PU2, WAV from the period,
; NOI from NR43) with falling neighbours. Bars: map rows 9-14 (lines 72-119),
; tiles BAR + 9 * fill + (peak row + 1). Lines 120-143 reflect lines 119-73
; (every other line), darker and rippling.

DEF BARS     EQU 20
DEF BAR_ROWS EQU 6
DEF BAR_MAX  EQU BAR_ROWS * 8 - 2

SpectrumInit::
    ld  de,GfxSpectrum
    call LoadTiles
    ld  hl,SCRN_ROW 9
    ld  bc,BAR_ROWS * 32
    ld  e,BAR
    call VramFill
    ld  de,SpecMirror
    ld  hl,T_SCY * 256 + 120
    ld  bc,24
    call StaticLines
    ld  a,LOGO_LINES            ; display list: 63, 72, 86, 102, 120-143
    ld  b,72
    call RasterPause
    ld  a,72
    ld  b,86
    call RasterPause
    ld  a,86
    ld  b,102
    call RasterPause
    ld  a,102
    ld  b,120
    call RasterPause
    ld  a,24
    ld  bc,120
    jp  StarsInit

SpectrumUpdate::
    call LogoSway
    call LogoRaster
    call SpecTargets
    call SpecBars
    call SpecRender

    BACK T_BGP, 0
    push hl
    call FlashPal               ; the logo lights up on beats
    pop hl
    FILL LOGO_LINES
    ld  a,PAL_NORMAL
    FILL 72 - LOGO_LINES
    ld  a,PAL_BARS_0
    FILL 14
    ld  a,PAL_BARS_1
    FILL 16
    ld  a,PAL_BARS_2
    FILL 18
    ld  de,SpecRefl
    REPT 24
        ld  a,[de]
        inc de
        ld  [hl+],a
    ENDR

    ld  hl,RipplePhase          ; reflection ripple
    ld  a,[hl]
    add 3
    ld  [hl],a
    ld  e,a
    ld  d,HIGH(SinTab) + 1
    BACK T_SCX, 120
    REPT 24
        ld  a,[de]
        ld  [hl+],a
        ld  a,e
        add 13
        ld  e,a
    ENDR
    jp  StarsUpdate

; SpecT[band] = target height from the four channels
SpecTargets:
    ld  hl,SpecT
    xor a
    REPT BARS
        ld  [hl+],a
    ENDR
    ; PU1, PU2, WAV: band from the period (11 bits) >> 3
    MACRO SPEC_TONE ; channel, NRx3, band table
        ld  a,[Disp + \1]
        and a
        jr  z,.skip\@
        ld  b,a
        add a
        add b                   ; amp = level * 3 (0..45)
        ld  b,a
        ld  a,[VizRegs + \2]
        rrca
        rrca
        rrca
        and $1F
        ld  c,a
        ld  a,[VizRegs + \2 + 1]
        and 7
        swap a
        add a
        or  c
        ld  l,a
        ld  h,HIGH(\3)
        ld  c,[hl]
        call AddPeak
.skip\@:
    ENDM
    SPEC_TONE 0, $13, PulseBand
    SPEC_TONE 1, $18, PulseBand
    SPEC_TONE 2, $1D, WaveBand
    PURGE SPEC_TONE
    ; NOI: wide, centred on the band of its clock
    ld  a,[Disp + 3]
    and a
    ret z
    ld  b,a
    add a
    add b
    srl a                       ; amp = level * 1.5
    ld  b,a
    ld  a,[VizRegs + $22]
    ld  l,a
    ld  h,HIGH(NoiseBand)
    ld  c,[hl]
    call AddPeak
    dec c
    dec c
    call AddPeak
    inc c
    inc c
    inc c
    inc c
    jp  AddPeak

; b = amplitude, c = band: SpecT[c +- k] = max(SpecT, amp * (1, 3/4, 1/2, 1/4))
; preserves bc
AddPeak:
    ld  h,HIGH(SpecT)
    ld  l,c
    ld  a,b
    call .max
    ld  a,b
    srl a
    srl a
    ld  d,a                     ; d = amp / 4
    ld  a,b
    sub d                       ; 3/4
    dec l
    call .max
    inc l
    inc l
    call .max
    ld  a,b
    srl a                       ; 1/2
    inc l
    call .max
    dec l
    dec l
    dec l
    dec l
    call .max
    ld  a,d                     ; 1/4
    dec l
    call .max
    ld  a,l
    add 6
    ld  l,a
    ld  a,d
    ; [l] = max([l], a) if l is a band; preserves a
.max
    ld  e,a
    ld  a,l
    cp  BARS
    ld  a,e
    ret nc
    cp  [hl]
    ret c
    ld  [hl],a
    ret

; bars rise to the target at once and fall; peaks hold, then fall. Half the
; bars per frame: the half SpecRender draws.
SpecBars:
    ld  a,[Frame]
    and 1
    jr  z,.first
    ld  a,BARS / 2
.first
    ld  c,a
    ld  b,0
    ld  hl,SpecH
    add hl,bc
    ld  d,h
    ld  e,l
    ld  hl,SpecT
    add hl,bc
    ld  c,BARS / 2
.bar
    ld  a,[hl]
    cp  4
    jr  c,.target
    ld  b,a                     ; a little movement on lit bars
    call Random
    and 3
    cpl
    inc a
    add b
.target
    cp  BAR_MAX
    jr  c,.capped
    ld  a,BAR_MAX
.capped
    ld  b,a                     ; b = target
    ld  a,[de]
    sub 4
    jr  nc,.fall
    xor a
.fall
    cp  b
    jr  nc,.keep
    ld  a,b
.keep
    ld  [de],a                  ; height
    ld  b,a
    push hl
    ld  hl,SpecP - SpecH        ; peak of this bar
    add hl,de
    ld  a,[hl]
    cp  b
    jr  z,.peak_up
    jr  nc,.peak_fall
.peak_up
    ld  [hl],b
    ld  a,SpecHold - SpecP
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  [hl],10
    jr  .peak_done
.peak_fall
    push hl
    ld  a,SpecHold - SpecP
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    and a
    jr  z,.drop
    dec [hl]
    pop hl
    jr  .peak_done
.drop
    pop hl
    dec [hl]
.peak_done
    pop hl
    inc hl
    inc de
    dec c
    jr  nz,.bar
    ret

; half the bars per frame into BarBuf (20 bars x their 6 tiles, map rows 9-14)
SpecRender:
    ld  a,[Frame]
    and 1
    jr  z,.first
    ld  a,BARS / 2
.first
    ld  [SpecX],a
    ld  a,BARS / 2
    ld  [SpecN],a
.bar
    ld  a,[SpecX]
    ld  c,a
    ld  b,0
    ld  hl,SpecH
    add hl,bc
    ld  d,[hl]                  ; d = height
    ld  hl,SpecP
    add hl,bc
    ld  e,[hl]                  ; e = peak
    push de
    ld  l,d                     ; de = BarRows + height * 6 (bottom row first)
    ld  h,0
    add hl,hl
    ld  d,h
    ld  e,l
    add hl,hl
    add hl,de
    ld  de,BarRows
    add hl,de
    ld  d,h
    ld  e,l
    ld  hl,BarBuf + BAR_ROWS - 1
    REPT BAR_ROWS
        add hl,bc
    ENDR
    REPT BAR_ROWS
        ld  a,[de]
        inc de
        ld  [hl-],a
    ENDR
    pop de
    ; peak: in row peak / 8 from the bottom, tile + peak % 8 + 1
    ld  a,e
    and 7
    inc a
    ld  b,a
    ld  a,e
    rrca
    rrca
    rrca
    and 31
    ld  c,a
    ld  a,BAR_ROWS - 1
    sub c                       ; row from the top
    ld  c,a
    ld  a,[SpecX]
    add a
    ld  d,a
    add a
    add d                       ; * 6
    add c
    ld  hl,BarBuf
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    add b
    ld  [hl],a
    ld  hl,SpecX
    inc [hl]
    ld  hl,SpecN
    dec [hl]
    jr  nz,.bar
    ld  a,1
    ld  [SpecDirty],a
    ret

; VBlank: up to half the bars, going on after the last one copied. Bar by bar:
; in dense songs VBlank runs out, and bars copied row by row were torn (or their
; bottom rows never came)
SpectrumVBlank::
    ld  a,[SpecDirty]
    and a
    ret z
    xor a
    ld  [SpecDirty],a
    ld  a,[SpecBar]
    cp  BARS
    jr  c,.start
    xor a
.start
    ld  e,a
    ASSERT HIGH(SCRN_ROW 9) == HIGH(SCRN_ROW (9 + BAR_ROWS - 1) + BARS)
    add LOW(SCRN_ROW 9)
    ld  l,a                     ; hl = the bar's top tile in the map
    ld  h,HIGH(SCRN_ROW 9)
    ld  a,e
    add BARS / 2
    cp  BARS
    jr  c,.end
    ld  a,BARS
.end
    add LOW(SCRN_ROW 9)
    ldh [hSpecEnd],a            ; l after the last bar
    ld  a,e                     ; de = BarBuf + 6 * bar
    add a
    ld  d,a
    add a
    add d
    add LOW(BarBuf)
    ld  e,a
    adc HIGH(BarBuf)
    sub e
    ld  d,a
    ld  bc,32
.bar
    REPT BAR_ROWS - 1
        ld  a,[de]
        inc de
        ld  [hl],a
        add hl,bc
    ENDR
    ld  a,[de]
    inc de
    ld  [hl],a
    ld  a,l                     ; the next bar's top tile
    sub (BAR_ROWS - 1) * 32 - 1
    ld  l,a
    ldh a,[hSpecEnd]
    cp  l
    jr  z,.done
    VBLANK_WINDOW .done         ; (a music tick may run between bars)
    jr  .bar
.done
    ld  a,l
    sub LOW(SCRN_ROW 9)
    ld  [SpecBar],a
    ret

BarRows:                        ; per height 0..48: tiles of the 6 rows, bottom first
    FOR BH, 49
        FOR BR, BAR_ROWS
            DEF BF = BH - 8 * BR
            IF BF < 0
                DEF BF = 0
            ELIF BF > 8
                DEF BF = 8
            ENDC
            db  BAR + 9 * BF
        ENDR
    ENDR

SpecMirror:                     ; line 120 + k shows line 119 - 2k
    FOR K, 24
        db  (-1 - 3 * K) & 255
    ENDR

SpecRefl:                       ; reflection palettes, fading out
    db  PAL_REFL, PAL_REFL, PAL_REFL, PAL_REFL, PAL_REFL, PAL_REFL, PAL_REFL, PAL_REFL
    db  PAL_REFL, PAL_REFL_DARK, PAL_REFL, PAL_REFL_DARK, PAL_REFL, PAL_REFL_DARK, PAL_REFL, PAL_REFL_DARK
    db  PAL_REFL_DARK, PAL_REFL, PAL_REFL_DARK, PAL_REFL_DARK, PAL_REFL, PAL_REFL_DARK, PAL_REFL_DARK, PAL_REFL_DARK

; ===========================================================================
; 4 SUNSET: a striped sun on the horizon (line 112) and a perspective grid
;
; The map (mkgfx: SunsetMap) holds the sun and the floor's lines towards the
; vanishing point. Horizontal grid lines are palettes: on the lines where a
; grid line is, colour 0 turns lit. Depth runs with the music; the floor sways
; by shifting each line in proportion to its distance from the horizon.

DEF HORIZON EQU 112

SunsetInit::
    ld  de,GfxSunset
    call LoadTiles
    UI_BANK SunsetMap
    ld  de,SunsetMap
    ld  hl,SCRN_ROW 9
    ld  bc,9 * 32
    call VramCopy
    UI_BANK SinTab
    ld  a,LOGO_LINES            ; display list: 63, 94, 98-143
    ld  b,94
    call RasterPause
    ld  a,94
    ld  b,98
    call RasterPause
    ld  a,20
    ld  bc,HORIZON
    jp  StarsInit

SunsetUpdate::
    call LogoSway
    ld  a,[SwayPhase]           ; ... and floats up and down (LogoY -4..0)
    add a
    ld  l,a
    ld  h,HIGH(SinTab) + 2
    ld  a,[hl]
    sub 2
    ld  [LogoY],a
    call LogoRaster

    ld  a,[Beat]
    and a
    jr  z,.no_beat
    ld  a,8
    ld  [FlashT],a
.no_beat
    ld  a,[FlashT]
    and a
    jr  z,.no_flash
    dec a
    ld  [FlashT],a
.no_flash

    ; palettes: logo and name, then the sun (a gradient, white when flashing)
    BACK T_BGP, 0
    ld  a,PAL_NORMAL
    FILL 94
    ld  a,[FlashT]
    and a
    ld  a,PAL_NORMAL
    jr  nz,.flash
    ld  a,PAL_SUN_1
    FILL 22
    jr  .stripes
.flash
    FILL 18
.stripes                        ; gaps in the lower sun, moving down
    ld  a,[Frame]
    and 3
    jr  nz,.no_step
    ld  hl,SunPhase
    inc [hl]
.no_step
    BACK T_BGP, 98
    ld  a,[SunPhase]
    ld  c,a
    ld  b,0                     ; k = 0..13
.gap
    ld  a,b
    sub c
    and 7
    ld  e,a
    ld  a,b                     ; width 1 + k / 5
    srl a
    srl a
    srl a
    inc a
    cp  e
    jr  c,.no_gap
    jr  z,.no_gap
    ld  [hl],PAL_SUN_GAP
.no_gap
    inc l
    inc b
    ld  a,b
    cp  HORIZON - 98
    jr  nz,.gap

    ; horizon and floor
    BACK T_BGP, HORIZON
    ld  a,[FlashT]
    and a
    ld  a,PAL_HORIZON
    jr  z,.hor
    ld  a,PAL_HORIZON_HI
.hor
    ld  [hl+],a
    ld  a,PAL_FLOOR_FAR
    FILL 7
    ld  a,PAL_NORMAL
    FILL 24

    ; depth: 0.19 .. 0.9 grid units per frame with the music
    ld  a,[Energy]
    ld  b,a
    add a
    add b                       ; energy * 3
    add $30
    ld  c,a
    ld  hl,GridPos
    ld  a,[hl]
    add c
    ld  [hl+],a
    ld  a,[hl]
    adc 0
    ld  [hl],a
    and 15
    ld  c,a                     ; c = phase in the grid square
    ld  a,16
    sub c
    ld  e,a                     ; e = depth of the nearest line
    ld  d,HIGH(DepthLine)
    ldh a,[hBack]
    add T_BGP
    ld  h,a
.line
    ld  a,[de]                  ; lines below the horizon (255: in front of us)
    cp  32
    jr  nc,.next
    and a
    jr  z,.next
    ld  b,a
    add HORIZON
    ld  l,a
    ld  a,[hl]
    and $FC
    ld  c,a                     ; that line's palette without colour 0
    ld  a,b                     ; lit: dark far away, light near
    cp  10
    ld  a,c
    jr  nc,.near
    or  2
    ld  [hl],a
    jr  .next
.near
    or  1
    ld  [hl],a
    ld  a,b
    cp  18
    jr  c,.next
    inc l                       ; near lines are 2 px thick
    ld  a,l
    cp  144
    jr  nc,.next
    ld  a,[hl]
    and $FC
    or  1
    ld  [hl],a
.next
    ld  a,e
    add 16
    ld  e,a
    jr  nc,.line

    ; sway: line HORIZON + d shifts by sway * d / 32
    ld  a,[Frame]
    and 1
    jr  nz,.no_sway
    ld  hl,SunSway
    inc [hl]
.no_sway
    ld  a,[SunSway]
    ld  l,a
    ld  h,HIGH(SinTab) + 15
    ld  a,[hl]
    ld  e,a                     ; de = sway * 8, signed
    rla
    sbc a
    ld  d,a
    REPT 3
        sla e
        rl  d
    ENDR
    ldh a,[hBack]               ; bc = SCX entry, hl = offset (8.8)
    ld  b,a
    ld  c,HORIZON
    ld  hl,0
    REPT 144 - HORIZON
        ld  a,h
        cpl
        inc a
        ld  [bc],a
        inc c
        add hl,de
    ENDR
    jp  StarsUpdate

SunsetVBlank::
    ret

; ===========================================================================
; 5 CRACKTRO: copper bars + tech-tech logo, big scroller
;
; Behind the logo, four copper bars (palette per line: colour 0 lit) move on
; sines; each glows with its channel's level. The scroller is map row 18 in a
; double-width font; lines 104-127 show its 8 pixel lines 3x tall (SCY per
; line), lines 130-141 a squashed, rippling reflection.

DEF CR_ROW  EQU 18
DEF CR_Y    EQU 104

CrackInit::
    ld  de,GfxCrack
    call LoadTiles
    ld  de,CrackScy
    ld  hl,T_SCY * 256 + CR_Y
    ld  bc,CrackScyEnd - CrackScy
    call StaticLines
    ld  a,LOGO_LINES            ; display list: 1-63, 104-142
    ld  b,CR_Y
    call RasterPause
    ld  a,CR_Y + 38
    call RasterStop
    ld  hl,ScrollText
    ld  a,l
    ld  [ScrollPtr],a
    ld  a,h
    ld  [ScrollPtr + 1],a
    ld  a,24
    ld  bc,(70 << 8) | 33       ; lines 70-102
    jp  StarsInit

CrackUpdate::
    ld  a,[Energy]              ; tech-tech grows with the music: 2..8
    rrca
    rrca
    rrca
    and 7
    add 2
    cp  8
    jr  c,.wob
    ld  a,8
.wob
    ld  [LogoWob],a
    ld  hl,LogoWobPhase
    ld  a,[hl]
    add 3
    ld  [hl],a
    ld  a,4
    ld  [LogoWobStep],a
    call LogoRaster
    ld  a,1                     ; copper bars: every line
    ld  [RasterStart],a
    call CopperBars

    ; palettes below the logo: always the same, but a fade changes them in the
    ; buffer: write them while fading, then once more into each buffer
    ld  hl,CrPalClean
    ld  a,[FadeLevel]
    and a
    jr  z,.no_fade
    ld  [hl],0
    jr  .pal
.no_fade
    ld  a,[hl]
    cp  2
    jp  nc,.pal_done
    inc [hl]
.pal
    BACK T_BGP, LOGO_LINES
    ld  a,PAL_NORMAL
    FILL CR_Y - LOGO_LINES
    ld  de,CrackPal
    REPT 24 + 2 + 12 + 2
        ld  a,[de]
        inc de
        ld  [hl+],a
    ENDR
.pal_done

    ; scroller: 2 px per frame, wavy; reflection ripples
    ld  a,[CrackScroll]
    add 2
    ld  [CrackScroll],a
    ld  c,a
    ld  hl,CrackWave            ; a slow bend through the letters
    ld  a,[hl]
    add 2
    ld  [hl],a
    ld  e,a
    ld  d,HIGH(SinTab) + 2
    BACK T_SCX, CR_Y
    REPT 24
        ld  a,[de]
        add c
        ld  [hl+],a
        ld  a,e
        add 3
        ld  e,a
    ENDR
    ld  a,c
    ld  [hl+],a
    ld  [hl+],a
    ld  d,HIGH(SinTab) + 2
    REPT 12
        ld  a,[de]
        add c
        ld  [hl+],a
        ld  a,e
        add 21
        ld  e,a
    ENDR
    ld  a,c
    and 7
    call z,CrackNextTile
    jp  StarsUpdate

; the tile entering on the right: half of the current character
CrackNextTile:
    ld  a,[CrackScroll]
    rrca
    rrca
    rrca
    add 21
    and 31
    ld  [CrNewX],a
    ld  a,[CharHalf]
    xor 1
    ld  [CharHalf],a
    jr  z,.right
    ld  hl,ScrollPtr            ; left half: next character
    ld  a,[hl+]
    ld  h,[hl]
    ld  l,a
    ld  a,[hl+]
    cp  $FF
    jr  nz,.char
    ld  hl,ScrollText
    ld  a,[hl+]
.char
    ld  [CurChar],a
    ld  a,l
    ld  [ScrollPtr],a
    ld  a,h
    ld  [ScrollPtr + 1],a
    ld  b,0
    jr  .tile
.right
    ld  b,1
.tile
    ld  a,[CurChar]
    and a
    jr  z,.space
    sub FONT_FIRST
    add a
    add b
    add WIDE_FONT
.space
    ld  [CrNewTile],a
    ld  a,1
    ld  [CrNewDirty],a
    ret

CrackVBlank::
    ld  a,[CrNewDirty]
    and a
    ret z
    xor a
    ld  [CrNewDirty],a
    ld  a,[CrNewX]
    ld  l,a
    ld  h,0
    ld  de,SCRN_ROW CR_ROW
    add hl,de
    ld  a,[CrNewTile]
    ld  [hl],a
    ret

; copper bars: palettes for lines 0-62, colour 0 lit where a bar is (the
; brightest bar wins: a smaller palette value)
CopperBars:
    BACK T_BGP, 0
    ld  a,PAL_NORMAL
    FILL LOGO_LINES
    ld  hl,CopPhase
    ld  a,[hl]
    add 2
    ld  [hl],a
    ld  c,0                     ; c = channel
.bar
    ld  hl,Disp
    ld  a,l
    add c
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    ld  hl,BarLevel
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    and a
    jr  z,.next
    dec a                       ; de = CopProf + (level - 1) * 8
    add a
    add a
    add a
    ld  de,CopProf
    add e
    ld  e,a
    adc d
    sub e
    ld  d,a
    ld  a,c                     ; top line = 28 - 3 + sin(phase + c * 80) / 4
    swap a
    ld  b,a
    add a
    add a
    add b
    ld  b,a
    ld  a,[CopPhase]
    add b
    ld  l,a
    ld  h,HIGH(Sin127)
    ld  a,[hl]
    sra a
    sra a
    add 28 - 3                  ; -6..56 (negative: unused entries 250-255)
    ld  l,a
    ldh a,[hBack]
    add T_BGP
    ld  h,a
    REPT 7
        ld  a,[de]
        inc de
        cp  [hl]
        jr  nc,.keep\@
        ld  [hl],a
.keep\@:
        inc l
    ENDR
.next
    inc c
    ld  a,c
    cp  4
    jr  nz,.bar
    ret

CrackScy:                       ; SCY for lines 104-141
    FOR Y, CR_Y, CR_Y + 24      ; text 3x tall
        db  (CR_ROW * 8 + (Y - CR_Y) / 3 - Y) & 255
    ENDR
    FOR Y, CR_Y + 24, CR_Y + 26 ; gap: an empty row
        db  (20 * 8 - Y) & 255
    ENDR
    FOR Y, CR_Y + 26, CR_Y + 38 ; reflection: every other line, upside down
        db  (CR_ROW * 8 + (23 - 2 * (Y - CR_Y - 26)) / 3 - Y) & 255
    ENDR
CrackScyEnd:

CrackPal:                       ; lines 104-143
    db  PAL_TEXT_1, PAL_TEXT_1, PAL_TEXT_1
    REPT 9
        db  PAL_NORMAL
    ENDR
    REPT 6
        db  PAL_TEXT_1
    ENDR
    REPT 6
        db  PAL_TEXT_2
    ENDR
    db  PAL_NORMAL, PAL_NORMAL
    db  PAL_TEXT_2, PAL_TEXT_2, PAL_TEXT_2, PAL_REFL_DARK, PAL_TEXT_2, PAL_REFL_DARK
    db  PAL_TEXT_2, PAL_REFL_DARK, PAL_REFL_DARK, PAL_TEXT_2, PAL_REFL_DARK, PAL_REFL_DARK
    db  PAL_NORMAL, PAL_NORMAL

BarLevel:                       ; channel level -> copper bar level
    db  0, 0, 0, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2

DEF COP_1 EQU (PAL_NORMAL & $FC) | 2   ; colour 0 dark
DEF COP_2 EQU (PAL_NORMAL & $FC) | 1   ; colour 0 light
CopProf:                        ; bar profiles (7 lines), levels 1 and 2
    db  PAL_NORMAL, PAL_NORMAL, COP_1, COP_1, COP_1, PAL_NORMAL, PAL_NORMAL, 0
    db  PAL_NORMAL, COP_1, COP_1, COP_2, COP_1, COP_1, PAL_NORMAL, 0

; ===========================================================================
; Tables in the UI bank (tables.inc) and the scroll text, same section

INCLUDE "tables.inc"
ScrollText:
    SCROLL_TEXT
    db  $FF

; ===========================================================================
; RAM

SECTION "scene_ram", WRAMX
SceneRam::                      ; cleared when a scene starts
LogoX:        ds 1
LogoY:        ds 1
LogoWob:      ds 1
LogoWobPhase: ds 1
LogoWobStep:  ds 1
LogoZoom:     ds 1
SwayPhase:    ds 1
FlashT:       ds 1
StarCount:    ds 1
StarAcc:      ds 1
StarIdx:      ds 1
StarBoost:    ds 1
UNION
; CLASSIC
MetersDirty:  ds 1
MeterRow:     ds 1              ; VBlank copy: next row
BurstT:       ds 1
BurstWait:    ds 1
BobAmpX:      ds 1
BobAmpY:      ds 1
BobKick:      ds 1
BobT:         ds 2              ; travel along the curve, 8.8
BobM:         ds 2              ; shape (x phase), 8.8
BobA:         ds 1
BobB:         ds 1
MeterBuf:     ds SEGS * 4
NEXTU
; SCOPE
SqBuf:        ds 4
SqDirty:      ds 1
WobT:         ds 1
NEXTU
; SPECTRUM
SpecH:        ds BARS
SpecP:        ds BARS
SpecHold:     ds BARS
SpecBar:      ds 1              ; VBlank copy: next bar (20 = 0)
SpecX:        ds 1
SpecN:        ds 1
SpecDirty:    ds 1
RipplePhase:  ds 1
BarBuf:       ds BAR_ROWS * BARS
NEXTU
; SUNSET
SunPhase:     ds 1
SunSway:      ds 1
GridPos:      ds 2
NEXTU
; CRACKTRO
CrackScroll:  ds 1
CrPalClean:   ds 1              ; buffers with unfaded palettes since the last fade
CrackWave:    ds 1
CopPhase:     ds 1
CharHalf:     ds 1
CurChar:      ds 1
ScrollPtr:    ds 2
CrNewX:       ds 1
CrNewTile:    ds 1
CrNewDirty:   ds 1
ENDU
SceneRamEnd::

SECTION "spec_targets", WRAMX, ALIGN[8]
SpecT:        ds BARS           ; SPECTRUM: target height per band

SECTION "star_steps", HRAM
hSpecEnd:     ds 1
hStarStep:    ds 4              ; pixels per frame for each star layer
