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
;   1 CLASSIC   the original screen: waveform + LED meters, stars, the logo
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
; or until the end of the frame (RasterStop)
RasterStop:
    ld  b,0
RasterPause:
    ld  l,a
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
; Back buffer SCX/SCY for lines 0-63 from LogoX (sway), LogoWob/WobPhase/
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
    ld  a,c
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
; 1 CLASSIC: logo, scrolling waveform, LED meters

DEF WAVE_ROW  EQU 9             ; 4 rows: outer-up, inner-up, inner-down, outer-down
DEF WAVE_COL  EQU 1
DEF WAVE_W    EQU 18            ; tiles, 2 samples each
DEF WAVE_N    EQU WAVE_W * 2    ; samples of history
DEF METER_ROW EQU 14            ; 4 rows: PU1 PU2 WAV NOI
DEF LABEL_COL EQU 1
DEF METER_COL EQU 4
DEF SEGS      EQU 15            ; one segment per volume step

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
    ld  hl,WaveHist
    ld  bc,WAVE_N
    ld  a,1
    call MemFill
    call RenderWave
    call RenderMeters
    ld  a,1
    ld  [WaveDirty],a
    ld  [MetersDirty],a
    ld  a,LOGO_LINES            ; nothing changes below the logo
    call RasterStop
    ld  a,24
    ld  bc,104                  ; lines 0-103: not behind the meters
    jp  StarsInit

ClassicUpdate::
    call LogoSway
    call TechBurst
    call LogoRaster
    BACK T_BGP, 0
    ld  a,PAL_NORMAL
    FILL 144
    ld  a,[Frame]               ; waveform and meters on alternate frames
    and 1
    jr  nz,.meters
    call PushWave
    call RenderWave
    ld  a,1
    ld  [WaveDirty],a
    jp  StarsUpdate
.meters
    call RenderMeters
    ld  a,1
    ld  [MetersDirty],a
    jp  StarsUpdate

; a row at a time; a music tick may run in between (VBLANK_WINDOW), and if
; VBlank is over then, the copy is done again next frame
ClassicVBlank::
    ld  a,[WaveDirty]
    and a
    jp  z,.not_wave
    xor a
    ld  [WaveDirty],a
    ld  hl,WaveBuf
    FOR ROW, 4
        IF ROW
            VBLANK_WINDOW .wave_later
        ENDC
        ld  de,SCRN_ROW (WAVE_ROW + ROW) + WAVE_COL
        REPT WAVE_W
            ld  a,[hl+]
            ld  [de],a
            inc e
        ENDR
    ENDR
    ret
.wave_later
    ld  a,1
    ld  [WaveDirty],a
    ret
.not_wave
    ld  a,[MetersDirty]
    and a
    ret z
    xor a
    ld  [MetersDirty],a
    ld  hl,MeterBuf
    FOR ROW, 4
        IF ROW
            VBLANK_WINDOW .meters_later
        ENDC
        ld  de,SCRN_ROW (METER_ROW + ROW) + METER_COL
        REPT SEGS
            ld  a,[hl+]
            ld  [de],a
            inc e
        ENDR
    ENDR
    ret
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

; Waveform: history of the combined level, newest on the right
PushWave:
    ld  a,[Energy]              ; 0..60
    ld  hl,AmpTab               ; -> amplitude 0..8 in 2-pixel steps
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    ld  c,a                     ; texture: take off 0..amp/2 at random
    srl a
    ld  b,a
    call Random
    and 3
    cp  b
    jr  c,.tex_ok
    ld  a,b
.tex_ok
    ld  b,a
    ld  a,c
    sub b
    jr  nz,.nonzero
    inc a                       ; keep a thin line in silence
.nonzero
    ld  b,a

    ld  hl,WaveHist             ; scroll left by one sample
    ld  c,WAVE_N - 1
.shift
    inc hl
    ld  a,[hl-]
    ld  [hl+],a
    dec c
    jr  nz,.shift
    ld  [hl],b
    ret

; \1 = index table, \2 = up row, \3 = mirrored down row
MACRO WAVE_PASS
    ld  hl,WaveHist
    ld  de,WaveBuf + \2 * WAVE_W
    ld  c,WAVE_W
.col\@:
    ld  a,[hl+]                 ; left sample
    swap a
    ld  b,a
    ld  a,[hl+]                 ; right sample
    or  b
    push hl
    ld  l,a
    ld  h,HIGH(\1)
    ld  a,[hl]                  ; tile offset for this pair
    pop hl
    ld  b,a
    add WAVE_UP
    ld  [de],a
    push de
    ld  a,e
    add (\3 - \2) * WAVE_W
    ld  e,a
    jr  nc,.no_carry\@
    inc d
.no_carry\@:
    ld  a,b
    add WAVE_DN
    ld  [de],a
    pop de
    inc de
    dec c
    jr  nz,.col\@
ENDM

RenderWave:
    WAVE_PASS WaveOuterTab, 0, 3
    WAVE_PASS WaveInnerTab, 1, 2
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

AmpTab:                         ; combined level 0..60 -> round(sqrt(1.2 * level)), max 8
    db  0, 1, 2, 2, 2, 2, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6
    db  6, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 7, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8

; ===========================================================================
; 2 SCOPE: big mirrored waveform, smooth scroll, four channel squares
;
; Map rows 9-12 hold the upper half (lines 72-103) as a polyline: one sample
; per tile edge, tile (a, b) = line from height a to b (SCOPE_SEG tiles). The
; raster shows lines 104-135 as a mirror of 103-72 (SCY per line) and scrolls
; both halves with SCX. Row 17: labels and squares, centred with SCX = -4.

DEF SCOPE_SQ_ROW EQU 17

ScopeInit::
    ld  de,GfxScope
    call LoadTiles
    ld  hl,SCRN_ROW 9
    ld  bc,4 * 32
    ld  e,SCOPE_SEG
    call VramFill
    ld  de,ScopeLabels
    ld  hl,SCRN_ROW SCOPE_SQ_ROW
    ld  b,ScopeLabelsEnd - ScopeLabels
    call VramText
    ld  de,ScopeMirror
    ld  hl,T_SCY * 256 + 104
    ld  bc,32
    call StaticLines
    ld  hl,T_SCX * 256 + 136
    ld  b,8
    ld  a,-4 & 255
    call StaticFill
    ld  a,64                    ; display list: 64, 72, 104-136
    ld  b,72
    call RasterPause
    ld  a,72
    ld  b,104
    call RasterPause
    ld  a,136
    call RasterStop
    ld  a,28
    ld  bc,136
    jp  StarsInit

ScopeUpdate::
    call LogoSway
    call LogoBounce
    call LogoRaster
    BACK T_BGP, 0
    ld  a,PAL_NORMAL
    FILL 72
    ld  de,ScopeBgp
    REPT 64
        ld  a,[de]
        inc de
        ld  [hl+],a
    ENDR
    ld  a,PAL_NORMAL
    FILL 8
    ld  a,[ScopeScroll]         ; 2 px per frame
    add 2
    ld  [ScopeScroll],a
    ld  c,a
    BACK T_SCX, 72
    ld  a,c
    FILL 64
    ld  a,c
    and 7
    call z,ScopeColumn
    call ScopeSquares
    jp  StarsUpdate

; next 8 px of waveform: a new sample, tiles for the column entering on the right
ScopeColumn:
    ld  hl,Pulse                ; level: (energy + sum of pulses) / 2, 0..60
    ld  a,[hl+]
    add [hl]
    inc hl
    add [hl]
    inc hl
    add [hl]
    ld  hl,Energy
    add [hl]
    rra
    ld  hl,ScopeAmp
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    ld  c,a
    srl a
    srl a
    ld  b,a                     ; texture: take off 0..amp/4 at random
    call Random
    and 7
    cp  b
    jr  c,.tex
    ld  a,b
.tex
    ld  b,a
    ld  a,c
    sub b
    ld  e,a                     ; e = new height (right edge)
    ld  a,[ScopeLast]
    ld  d,a                     ; d = previous height (left edge)
    ld  a,e
    ld  [ScopeLast],a
    ld  hl,ScopeCol + 3         ; bottom row (12) first
    ld  c,4
.row
    ld  a,d
    call ClampSeg
    ld  b,a
    add a
    add a
    add b
    add a                       ; * 10
    ld  b,a
    ld  a,e
    call ClampSeg
    add b
    add SCOPE_SEG
    ld  [hl-],a
    ld  a,d
    sub 8
    ld  d,a
    ld  a,e
    sub 8
    ld  e,a
    dec c
    jr  nz,.row
    ld  a,[ScopeScroll]         ; column entering on the right: scroll / 8 + 20
    rrca
    rrca
    rrca
    add 20
    and 31
    ld  [ScopeColX],a
    ld  a,1
    ld  [ScopeColDirty],a
    ret

; a = height in this tile row (signed) -> clamp(-1..8) + 1
ClampSeg:
    bit 7,a
    jr  nz,.below
    cp  9
    jr  c,.ok
    ld  a,8
.ok
    inc a
    ret
.below
    xor a
    ret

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

; logo lift on beats: LogoY from a short bounce curve
LogoBounce:
    ld  a,[Beat]
    and a
    jr  z,.no_beat
    ld  a,8
    ld  [BounceT],a
.no_beat
    ld  a,[BounceT]
    and a
    jr  z,.set
    dec a
    ld  [BounceT],a
.set
    ld  hl,BounceCurve
    add l
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,[hl]
    ld  [LogoY],a
    ret

ScopeVBlank::
    ld  a,[ScopeColDirty]
    and a
    jr  z,.squares
    xor a
    ld  [ScopeColDirty],a
    ASSERT LOW(SCRN_ROW 9) == $20 && HIGH(SCRN_ROW 9) == HIGH(SCRN_ROW 12 + 31)
    ld  a,[ScopeColX]
    add LOW(SCRN_ROW 9)
    ld  l,a
    ld  h,HIGH(SCRN_ROW 9)
    ld  de,ScopeCol
    REPT 4
        ld  a,[de]
        inc de
        ld  [hl],a
        ld  a,l
        add 32
        ld  l,a
    ENDR
.squares
    ld  a,[SqDirty]
    and a
    ret z
    xor a
    ld  [SqDirty],a
    ld  hl,SqBuf
    FOR CH, 4
        ld  a,[hl+]
        ld  [SCRN_ROW SCOPE_SQ_ROW + 3 + 5 * CH],a
    ENDR
    ret

ScopeLabels:
    db  "PU1", SCOPE_SQ, " PU2", SCOPE_SQ, " WAV", SCOPE_SQ, " NOI", SCOPE_SQ
ScopeLabelsEnd:

ScopeMirror:                    ; lines 104-135 show map lines 103-72
    FOR Y, 104, 136
        db  (207 - 2 * Y) & 255
    ENDR

ScopeBgp:                       ; lines 72-135
    FOR Y, 72, 136
        db  PAL_NORMAL
    ENDR

ScopeAmp:                       ; level 0..60 -> 30 * (level / 60) ^ 1.3 px
    db  0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 5, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10
    db  10, 11, 11, 12, 12, 13, 13, 14, 14, 15, 15, 16, 17, 17, 18, 18, 19, 19, 20, 21
    db  21, 22, 22, 23, 24, 24, 25, 26, 26, 27, 27, 28, 29, 29, 30

SqLevel:                        ; level 0..15 -> square tile
    FOR V, 16
        db  SCOPE_SQ + (V + 4) / 5
    ENDR

BounceCurve:                    ; index = frames left of the bounce; LogoY,
    ; never positive: lifting the logo would show the song name's top rows
    db  0, 0, 0, -1 & 255, -2 & 255, -3 & 255, -4 & 255, -4 & 255, -3 & 255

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
    ld  a,64                    ; display list: 64, 72, 86, 102, 120-143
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

; half the bars per frame into BarBuf (rows 9-14 x 20 columns)
SpecRender:
    ld  a,[Frame]
    and 1
    ld  [SpecHalf],a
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
    ld  hl,BarBuf + (BAR_ROWS - 1) * BARS
    add hl,bc
    ld  bc,-BARS
    REPT BAR_ROWS
        ld  a,[de]
        inc de
        ld  [hl],a
        add hl,bc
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
    add a
    add a
    add c
    add a
    add a                       ; * 20
    ld  c,a
    ld  a,[SpecX]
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

; VBlank: the half drawn last frame (6 rows x 10 tiles)
SpectrumVBlank::
    ld  a,[SpecDirty]
    and a
    ret z
    xor a
    ld  [SpecDirty],a
    ld  a,[SpecHalf]
    and a
    jr  nz,.second
    ld  hl,BarBuf
    ld  de,SCRN_ROW 9
    jr  .copy
.second
    ld  hl,BarBuf + BARS / 2
    ld  de,SCRN_ROW 9 + BARS / 2
.copy
    ld  c,BAR_ROWS
.row
    ld  a,c                     ; a music tick may run between rows
    cp  BAR_ROWS
    jr  z,.first_row
    VBLANK_WINDOW .later
.first_row
    REPT BARS / 2
        ld  a,[hl+]
        ld  [de],a
        inc e
    ENDR
    ld  a,l
    add BARS / 2
    ld  l,a
    adc h
    sub l
    ld  h,a
    ld  a,e
    add 32 - BARS / 2
    ld  e,a
    dec c
    jr  nz,.row
    ret
.later                          ; VBlank is over: the rest next frame
    ld  a,1
    ld  [SpecDirty],a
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
    ld  a,64                    ; display list: 64, 94, 98-143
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
    ld  a,LOGO_LINES            ; display list: 1-64, 104-142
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

    BACK T_BGP, LOGO_LINES
    ld  a,PAL_NORMAL
    FILL CR_Y - LOGO_LINES
    ld  de,CrackPal
    REPT 24 + 2 + 12 + 2
        ld  a,[de]
        inc de
        ld  [hl+],a
    ENDR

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

; copper bars: palettes for lines 0-63, colour 0 lit where a bar is (the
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

; Waveform tile offsets (CLASSIC), indexed by (left << 4) | right with
; amplitudes 0..8 (2-pixel steps, 16 pixels per half). Each tile pair holds
; 0..4 steps per 4-pixel column: "inner" rows touch the centre line, "outer"
; rows extend it.
SECTION "wave_tables", ROM0, ALIGN[8]
WaveInnerTab:
    FOR I, 256
        DEF TL = I >> 4
        DEF TR = I & 15
        IF TL > 4
            DEF TL = 4
        ENDC
        IF TR > 4
            DEF TR = 4
        ENDC
        db  TL * 5 + TR
    ENDR
WaveOuterTab:
    FOR I, 256
        DEF TL = (I >> 4) - 4
        DEF TR = (I & 15) - 4
        IF TL < 0
            DEF TL = 0
        ENDC
        IF TR < 0
            DEF TR = 0
        ENDC
        IF TL > 4
            DEF TL = 4
        ENDC
        IF TR > 4
            DEF TR = 4
        ENDC
        db  TL * 5 + TR
    ENDR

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
BounceT:      ds 1
FlashT:       ds 1
StarCount:    ds 1
StarAcc:      ds 1
StarIdx:      ds 1
StarBoost:    ds 1
UNION
; CLASSIC
WaveDirty:    ds 1
MetersDirty:  ds 1
BurstT:       ds 1
BurstWait:    ds 1
WaveHist:     ds WAVE_N
WaveBuf:      ds WAVE_W * 4
MeterBuf:     ds SEGS * 4
NEXTU
; SCOPE
ScopeScroll:  ds 1
ScopeLast:    ds 1
ScopeColX:    ds 1
ScopeColDirty: ds 1
ScopeCol:     ds 4
SqBuf:        ds 4
SqDirty:      ds 1
NEXTU
; SPECTRUM
SpecH:        ds BARS
SpecP:        ds BARS
SpecHold:     ds BARS
SpecHalf:     ds 1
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
hStarStep:    ds 4              ; pixels per frame for each star layer
