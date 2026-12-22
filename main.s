; main.s - lsdj-album front end (DMG): raster engine, scenes, controls
; Copyright (C) 2026  Mario 64 (github.com/M64GitHub)
; SPDX-License-Identifier: GPL-2.0-or-later
; Part of lsdj-album: https://github.com/M64GitHub/lsdj-album
;
; The screen is a set of "scenes" (scenes.s): different visualizers around the
; same logo and song name line. This file is the engine they share:
;
; - Raster engine. Every scanline has its own SCX, SCY, BGP and LCDC, taken from
;   tables the scenes fill in (tech-tech, mirrors, stretched text, gradients).
;   The LCD STAT interrupt fires at the start of each HBlank and writes the
;   values for the next line. Two table buffers: scenes write the back buffer,
;   the VBlank interrupt swaps them once a frame is complete.
; - Tiles. Lines 0-62 show BG tiles from $8000 (block 0: the logo), the rest
;   from $8800/$9000 (block 2: up to 127 tiles per scene, plus the free part of
;   block 1). Block 1 holds the font and the sprite tiles.
; - Sprites (stars) go behind the background: they show only on colour 0, the
;   black background, so they pass behind the logo.
; - Music. The player runs from the timer interrupt (360 Hz) with interrupts
;   enabled, so the raster interrupt can cut in. It switches ROM banks; the
;   timer ISR puts back the UI's bank (hUiBank) when it is done. Code and data
;   that interrupts use must be in ROM0.
; - Scene changes fade to black, load the next scene's tiles and map while the
;   screen is dark, and fade back in.
;
; Controls: A / RIGHT = next song, LEFT = previous song, B / DOWN = next scene,
; UP = previous scene, SELECT = scenes change by themselves on / off.

INCLUDE "ui.inc"
INCLUDE "gfx_const.inc"
INCLUDE "config.inc"

DEF NUM_SONGS EQUS "((SongLocationsEnd - SongLocations) / 4)"

    ASSERT (SongNamesEnd - SongNames) / 8 == NUM_SONGS, \
        "song name count differs from recorded song count"

; Clear the STAT request in IF. IF is read-modify-written: a timer overflow
; between the read and the write would be wiped out (a lost music tick). TIMA
; steps every 16 M-cycles, the read to the write takes 11: if TIMA is about to
; overflow ($FF), let it overflow first.
MACRO DROP_STAT_IRQ
.tima\@:
    ldh a,[rTIMA]
    inc a
    jr  z,.tima\@
    ldh a,[rIF]
    and ~IEF_STAT
    ldh [rIF],a
ENDM

DEF ST_RUN  EQU 0               ; scene states
DEF ST_OUT  EQU 1
DEF ST_IN   EQU 2

SECTION "vblank_vector", ROM0[$40]
    jp  VBlankISR

SECTION "stat_vector", ROM0[$48]
    push af
    ldh a,[rLY]                 ; as early as possible: served late, the
    push hl                     ; line would be the wrong one
    inc a
    jp  hStatISR                ; HRAM: see StatRom

; The timer ISR runs the player with interrupts on (the raster ISR must not
; wait), but with the timer itself masked so a tick never interrupts a tick.
; It continues over the unused serial and joypad vectors.
SECTION "timer_vector", ROM0[$50]
TimerISR:
    push af
    ldh a,[rIE]
    and ~IEF_TIMER
    ldh [rIE],a
    ei
    ldh a,[hInTick]             ; (a count: TpVizUpdate in the main loop sets it too)
    inc a
    ldh [hInTick],a
    IF DEBUG_CPU
        ldh a,[rDIV]
        ldh [hDbgT0],a
    ENDC
    call TpTick
    IF DEBUG_CPU
        push hl
        ldh a,[rDIV]
        ld  hl,hDbgT0
        sub [hl]
        ld  hl,hDbgMusic
        add [hl]
        ld  [hl],a
        pop hl
    ENDC
    ldh a,[hUiBank]             ; the player switched banks
    ld  [$2000],a
    xor a
    ld  [$3000],a
    ldh a,[hInTick]
    dec a
    ldh [hInTick],a
    di                          ; (IE: read-modify-write)
    ldh a,[rIE]
    or  IEF_TIMER
    ldh [rIE],a
    pop af
    reti

SECTION "header", ROM0[$100]
    nop
    jp  Start
    ds  $150 - @, 0             ; filled by rgbfix

SECTION "main", ROM0

Start:
    di
    ld  sp,$E000

    ; LCD may only be switched off during VBlank
.wait_vblank
    ldh a,[rLY]
    cp  144
    jr  c,.wait_vblank
    xor a
    ldh [rLCDC],a
    ldh [rIE],a                 ; (a flash cart's menu may leave some on)

    ; clear RAM: UI variables, the player's viz shadow, scene RAM, HRAM
    ld  hl,VarsStart
    ld  bc,VarsEnd - VarsStart
    xor a
    call MemFill
    ld  hl,VizRegs
    ld  bc,VizNewWave + 1 - VizRegs
    xor a
    call MemFill
    ld  hl,SceneRam
    ld  bc,SceneRamEnd - SceneRam
    xor a
    call MemFill
    ld  hl,ShadowOAM
    ld  bc,160
    xor a
    call MemFill
    ld  hl,$FF80
    ld  bc,$7F
    xor a
    call MemFill

    ld  hl,hOAMDMA              ; OAM DMA routine runs from HRAM
    ld  de,DmaRom
    ld  bc,DmaRomEnd - DmaRom
    call MemCopy
    ld  hl,hStatISR             ; ... and the raster ISR
    ld  de,StatRom
    ld  bc,StatRomEnd - StatRom
    call MemCopy
    ld  a,$C3                   ; hSceneVBlank: jp NoVBlank
    ldh [hSceneVBlank],a
    ld  a,LOW(NoVBlank)
    ldh [hSceneVBlank + 1],a
    ld  a,HIGH(NoVBlank)
    ldh [hSceneVBlank + 2],a
    call hOAMDMA

    ; VRAM: clear, then logo, font and sprite tiles, logo map
    ld  hl,$8000
    ld  bc,$2000
    xor a
    call MemFill
    ld  de,GfxCommon
    call LoadTiles
    UI_BANK LogoMap
    ld  de,LogoMap
    ld  hl,SCRN + (20 - LOGO_W) / 2
    ld  b,LOGO_H
.logo_row
    ld  c,LOGO_W
.logo_col
    ld  a,[de]
    inc de
    ld  [hl+],a
    dec c
    jr  nz,.logo_col
    push de
    ld  de,32 - LOGO_W
    add hl,de
    pop de
    dec b
    jr  nz,.logo_row
    UI_BANK SinTab

    ; raster tables: everything black until the first scene fades in
    ld  hl,RASTER_A
    ld  bc,$800
    xor a
    call MemFill
    ld  a,HIGH(RASTER_A)
    ldh [hFront],a
    ld  a,HIGH(RASTER_B)
    ldh [hBack],a
    FOR BUF, 2
        ld  hl,RASTER_A + BUF * $400 + T_BGP * 256
        ld  bc,256
        ld  a,PAL_BLACK
        call MemFill
    ENDR
    ld  a,PAL_BLACK
    ldh [rBGP],a
    ldh [rOBP0],a
    ldh [rOBP1],a
    ldh [hObp0],a
    ldh [hObp1],a

    ; first song, its name line
    ld  a,$FF
    ld  [ShownSong],a
    xor a
    call TpPlaySong
    call CheckSongChange
    call CopyName

    ld  a,$5A
    ld  [Seed],a
    ld  a,AUTO_SCENE
    ld  [AutoScene],a

    ; first scene, faded in from black
    ld  a,DEFAULT_SCENE
    ld  [Scene],a
    call EnterScene
    ld  a,8
    ld  [FadePos],a
    ld  a,3
    ld  [FadeLevel],a
    ld  a,ST_IN
    ld  [SceneState],a

    ; (the music timer: TpPlaySong in timedplay.s set it up)

    ld  a,STAT_HBLANK           ; STAT interrupt at the start of HBlank
    ldh [rSTAT],a
    ld  a,LCDC_LOGO
    ldh [rLCDC],a
    xor a
    ldh [rIF],a
    ld  a,IEF_VBLANK | IEF_STAT | IEF_TIMER
    ldh [rIE],a
    ei

; One frame per pass: wait until the VBlank ISR has shown the last one, then
; read the pad, follow the music and let the scene draw the next frame.
MainLoop:
    halt
    ldh a,[hReady]
    and a
    jr  nz,MainLoop

    IF DEBUG_CPU
        ldh a,[rDIV]
        ld  [DbgStart],a
        ldh a,[hVbl]
        ld  [DbgVbl],a
        di
        ldh a,[hDbgMusic]
        ld  b,a
        xor a
        ldh [hDbgMusic],a
        ei
        ld  hl,DbgMax + 2       ; music ticks in the last frame
        ld  a,b
        cp  [hl]
        jr  c,.no_mmax
        ld  [hl],a
.no_mmax
    ENDC
    call ReadInput
    call CheckSongChange
    call VizCatchUp
    call UpdateLevels
    call SceneControl
    IF DEBUG_CPU
        ldh a,[rDIV]
        ld  [DbgMid],a
    ENDC
    ld  hl,Frame
    inc [hl]
    ld  hl,SceneUpdatePtr
    ld  a,[hl+]
    ld  h,[hl]
    ld  l,a
    call CallHL
    call FinishFrame
    IF DEBUG_CPU
        call DebugCpu
    ENDC
    ld  a,1
    ldh [hReady],a
    jr  MainLoop

CallHL:
    jp  hl

; The visualizer catches up with the music; also while a scene loads (several
; frames: the queue would overflow in dense songs). TRASHES af, bc, de, hl
VizCatchUpKeep:                 ; (this one keeps bc, de, hl)
    push bc
    push de
    push hl
    call VizCatchUp
    pop hl
    pop de
    pop bc
    ret
VizCatchUp:
    ldh a,[rIE]                 ; not while booting: no queue yet
    and IEF_TIMER
    ret z
    ldh a,[hInTick]             ; VizVol may be half-written: no LevelsVBlank
    inc a
    ldh [hInTick],a
    call TpVizUpdate
    ldh a,[hInTick]
    dec a
    ldh [hInTick],a
    ret

NoVBlank:
    ret

; ---------------------------------------------------------------------------
; Interrupts (ROM0 only: they can run while the player has a music bank in)

; Start of HBlank: registers for the next line from the front table buffer.
; Runs from HRAM (copied there at boot) so the VBlank ISR can patch the
; buffer's page into the code. A line whose LCDC entry has LCDC_STOP set ends
; a run of lines (StatStop): RasterResume[line] says where the next run starts
; (0 = none), lines in between keep the registers.
StatRom:
LOAD "stat_hram", HRAM
hStatISR:                       ; a = line + 1 (from the vector)
    ld  l,a
hStatPage:
    ld  h,HIGH(RASTER_A)        ; patched: the front buffer
    ld  a,[hl]
    ldh [rSCX],a
    inc h
    ld  a,[hl]
    ldh [rSCY],a
    inc h
    ld  a,[hl]
    ldh [rBGP],a
    inc h
    ld  a,[hl]
    ldh [rLCDC],a
    bit 6,a                     ; LCDC_STOP
    jp  nz,StatStop
    pop hl
    pop af
    reti
ENDL
StatRomEnd:

; The line just written ends a run: wait for the next run (an LYC interrupt
; on the line before it, StatLyc) or stop until VBlank
StatStop:
    ld  h,HIGH(RasterResume)
    ld  a,[hl]                  ; line where the next run starts, 0 = none
    and a
    jr  z,.off
    dec a
    ldh [rLYC],a
    ld  a,STAT_LYC
    ldh [rSTAT],a
    DROP_STAT_IRQ               ; drop the request the STAT write made
    ld  a,$C3                   ; hStatISR: jp StatLyc
    ldh [hStatISR],a
    ld  a,LOW(StatLyc)
    ldh [hStatISR + 1],a
    ld  a,HIGH(StatLyc)
    ldh [hStatISR + 2],a
    pop hl
    pop af
    reti
.off
    ldh a,[rIE]
    and ~IEF_STAT
    ldh [rIE],a
    pop hl
    pop af
    reti

; LYC interrupt on the line before the raster starts: from now on at every
; HBlank, and hStatISR back to its first instructions (ld l,a / ld h,page)
StatLyc:
    ld  a,STAT_HBLANK
    ldh [rSTAT],a
    DROP_STAT_IRQ               ; drop the request the STAT write made
    ld  a,$6F
    ldh [hStatISR],a
    ld  a,$26
    ldh [hStatISR + 1],a
    ldh a,[hFront]
    ldh [hStatISR + 2],a
    pop hl
    pop af
    reti

; Start of VBlank: if the main loop finished a frame, show it (swap the
; raster tables, sprites, palettes, VRAM updates of the scene)
VBlankISR:
    push af
    push bc
    push de
    push hl
    ld  e,0                     ; e = 1: a new frame is shown
    ldh a,[hReady]
    and a
    jr  z,.line0                ; not ready: the same buffer once more
    xor a
    ldh [hReady],a
    ldh a,[hBack]
    ldh [hFront],a
    xor HIGH(RASTER_A ^ RASTER_B)
    ldh [hBack],a
    inc e
.line0                          ; line 0's registers, also when nothing was
    ldh a,[hFront]              ; swapped (the raster may have stopped early,
    ld  h,a                     ; with other values in the registers)
    ld  l,0
    ld  a,[hl]
    ldh [rSCX],a
    inc h
    ld  a,[hl]
    ldh [rSCY],a
    inc h
    ld  a,[hl]
    ldh [rBGP],a
    inc h
    ld  a,[hl]
    and ~LCDC_STOP
    ldh [rLCDC],a
    ; raster interrupt for the next frame: lines up to the buffer's start line
    ; keep line 0's values; an LYC interrupt on the line before switches on
    ; the per-line (HBlank) interrupt (StatLyc)
    ldh a,[hFront]
    add T_LCDC
    ld  h,a
    ld  l,RASTER_START
    ld  a,[hl]
    cp  2
    jr  c,.from_line_1
    dec a
    ldh [rLYC],a
    ld  a,STAT_LYC
    ldh [rSTAT],a
    ld  a,$C3                   ; hStatISR: jp StatLyc
    ldh [hStatISR],a
    ld  a,LOW(StatLyc)
    ldh [hStatISR + 1],a
    ld  a,HIGH(StatLyc)
    ldh [hStatISR + 2],a
    jr  .stat_on
.from_line_1
    ld  a,STAT_HBLANK
    ldh [rSTAT],a
    ld  a,$6F                   ; hStatISR: ld l,a / ld h,<front page>
    ldh [hStatISR],a
    ld  a,$26
    ldh [hStatISR + 1],a
    ldh a,[hFront]
    ldh [hStatISR + 2],a
.stat_on
    DROP_STAT_IRQ               ; (writing STAT asks for one on a DMG) none pending
    ldh a,[rIE]
    or  IEF_STAT
    ldh [rIE],a
    ld  hl,hVbl
    inc [hl]
    ; a new frame: sprites now (OAM DMA, interrupts off), then the VRAM
    ; updates, which let a waiting music tick in between their pieces
    dec e
    jr  nz,.levels
    ldh a,[hObp0]
    ldh [rOBP0],a
    ldh a,[hObp1]
    ldh [rOBP1],a
    call hOAMDMA
    VBLANK_WINDOW .levels
    ld  a,[NameDirty]
    and a
    call nz,CopyName
    VBLANK_WINDOW .levels
    call hSceneVBlank
.levels
    ldh a,[hInTick]             ; inside the player: VizVol may be half-written
    and a
    call z,LevelsVBlank
    pop hl
    pop de
    pop bc
    pop af
    reti

; ---------------------------------------------------------------------------
; Scenes

SceneTable:                     ; init (screen dark), update (each frame), VBlank (ROM0)
    dw ClassicInit, ClassicUpdate, ClassicVBlank
    dw ScopeInit, ScopeUpdate, ScopeVBlank
    dw SpectrumInit, SpectrumUpdate, SpectrumVBlank
    dw SunsetInit, SunsetUpdate, SunsetVBlank
    dw CrackInit, CrackUpdate, CrackVBlank
    ASSERT (@ - SceneTable) / 6 == NUM_SCENES

; a = scene to switch to (fades out first)
RequestScene:
    ld  [NextScene],a
    ld  a,ST_OUT
    ld  [SceneState],a
    xor a
    ld  [FadePos],a
    ret

; fades, and the automatic scene change
SceneControl:
    ld  a,[SceneState]
    cp  ST_OUT
    jr  z,.out
    cp  ST_IN
    jr  z,.in
    ld  a,[AutoScene]
    and a
    ret z
    ld  hl,SceneTimer
    inc [hl]
    jr  nz,.no_carry
    inc hl
    inc [hl]
    dec hl
.no_carry
    ld  a,[hl+]
    cp  LOW(SCENE_FRAMES)
    ret nz
    ld  a,[hl]
    cp  HIGH(SCENE_FRAMES)
    ret nz
    ld  a,[Scene]
    inc a
    cp  NUM_SCENES
    jr  c,RequestScene
    xor a
    jr  RequestScene

.out                            ; 2 frames per step; both buffers black at 8
    ld  hl,FadePos
    inc [hl]
    ld  a,[hl]
    cp  8
    jr  c,.set_level
    ld  a,[NextScene]
    ld  [Scene],a
    call EnterScene
    ld  a,ST_IN
    ld  [SceneState],a
    ld  a,8
    ld  [FadePos],a
    ld  a,3
    ld  [FadeLevel],a
    ret
.in
    ld  hl,FadePos
    dec [hl]
    ld  a,[hl]
    jr  nz,.set_level
    ld  [FadeLevel],a
    ld  a,ST_RUN
    ld  [SceneState],a
    ret
.set_level
    srl a
    cp  3
    jr  c,.lvl
    ld  a,3
.lvl
    ld  [FadeLevel],a
    ret

; Set up [Scene] while the screen is dark (or the LCD off): the scene's tiles,
; map and fixed raster values. Takes a few frames; the music keeps playing.
EnterScene:
    ld  a,LOW(NoVBlank)         ; no VRAM updates from the old scene
    ldh [hSceneVBlank + 1],a
    ld  a,HIGH(NoVBlank)
    ldh [hSceneVBlank + 2],a
    ld  hl,ShadowOAM            ; no sprites
    ld  bc,160
    xor a
    call MemFill
    ld  hl,SceneRam
    ld  bc,SceneRamEnd - SceneRam
    xor a
    call MemFill
    ld  a,PAL_NORMAL
    ld  [ObpBase0],a
    ld  [ObpBase1],a
    ld  hl,SCRN + SCENE_ROW * 32
    ld  bc,(32 - SCENE_ROW) * 32
    ld  e,0
    call VramFill
    call VizCatchUp
    call RasterDefaults
    call VizCatchUp
    ld  hl,SceneTimer
    xor a
    ld  [hl+],a
    ld  [hl],a

    ld  a,[Scene]               ; hl = SceneTable + scene * 6
    ld  l,a
    add a
    add l
    add a
    ld  l,a
    ld  h,0
    ld  de,SceneTable
    add hl,de
    ld  a,[hl+]                 ; init
    ld  e,a
    ld  a,[hl+]
    ld  d,a
    ld  a,[hl+]                 ; update
    ld  [SceneUpdatePtr],a
    ld  a,[hl+]
    ld  [SceneUpdatePtr + 1],a
    ld  a,[hl+]                 ; VBlank
    ld  b,a
    ld  c,[hl]
    push bc
    ld  h,d
    ld  l,e
    call CallHL
    call VizCatchUp
    pop bc
    ld  a,b
    ldh [hSceneVBlank + 1],a
    ld  a,c
    ldh [hSceneVBlank + 2],a
    ret

; both table buffers: SCX = SCY = 0, LCDC: logo tiles for lines 0-62
; (BGP is left alone: the screen stays dark until the scene draws it)
RasterDefaults:
    FOR BUF, 2
        ld  hl,RASTER_A + BUF * $400 + T_SCX * 256
        ld  bc,512
        xor a
        call MemFill
        ld  hl,RASTER_A + BUF * $400 + T_LCDC * 256
        ld  bc,LOGO_LINES
        ld  a,LCDC_LOGO
        call MemFill
        ld  bc,256 - LOGO_LINES
        ld  a,LCDC_SCENE
        call MemFill
        ld  a,1
        ld  [RASTER_A + BUF * $400 + T_LCDC * 256 + RASTER_START],a
    ENDR
    ld  [RasterStart],a
    ld  hl,RasterResume
    ld  bc,256
    xor a
    jp  MemFill

    IF LOGO_GRAD
; Logo bands (LOGOGRAD): from each band's first line on, colour 3 (the logo's
; brightest) is a few shades darker on the logo lines. While the logo lines are
; static (RasterStart = LOGO_LINES) each band is a display-list pause, one
; interrupt per band; with tech-tech or zoom every line is written anyway and
; the pauses are off.
MACRO LOGO_BAND ; first line, shades, end line
    BACK T_BGP, \1
    ld  d,HIGH(Dark3LUT) + (\2)
    bit 6,b
    jr  z,.lines\@
    ld  e,[hl]                  ; paused: the band shows its first line's values
    ld  a,[de]
    call Fill144End - ((\3) - (\1))
    jp  .marks\@
.lines\@
    REPT (\3) - (\1)
        ld  e,[hl]
        ld  a,[de]
        ld  [hl+],a
    ENDR
.marks\@
    ldh a,[hBack]
    add T_LCDC
    ld  h,a
    ld  l,\1
    ld  a,[hl]
    and ~LCDC_STOP
    or  b
    ld  [hl+],a
    ld  [hl],a                  ; (the next line too: see RasterPause)
    ld  a,\3
    ld  [RasterResume + (\1)],a   ; (read only on a line with LCDC_STOP)
    ld  [RasterResume + (\1) + 1],a
ENDM
LogoBands:
    ld  b,0
    ld  a,[RasterStart]
    cp  LOGO_LINES
    jr  nz,.bands
    ld  b,LCDC_STOP
    ld  a,LOGO_GRAD_FIRST
    ld  [RasterStart],a
.bands
    LOGO_GRAD_TABLE
    ret

    ENDC

; Last step of a frame: fade the back buffer's palettes, line 144 = line 0
FinishFrame:
    IF LOGO_GRAD
        call LogoBands
    ENDC
    ld  a,[FadeLevel]
    and a
    jr  z,.no_fade
    add HIGH(FadeLUT)
    ld  d,a
    BACK T_BGP, 0
    ld  c,144
.fade
    ld  e,[hl]
    ld  a,[de]
    ld  [hl+],a
    dec c
    jr  nz,.fade
    ld  a,[ObpBase0]
    ld  e,a
    ld  a,[de]
    ldh [hObp0],a
    ld  a,[ObpBase1]
    ld  e,a
    ld  a,[de]
    ldh [hObp1],a
    jr  .line144
.no_fade
    ld  a,[ObpBase0]
    ldh [hObp0],a
    ld  a,[ObpBase1]
    ldh [hObp1],a
.line144                        ; the raster ISR at line 143 writes entry 144
    BACK T_LCDC, RASTER_START
    ld  a,[RasterStart]
    ld  [hl],a
    BACK 0, 0
    REPT 4
        ld  a,[hl]
        ld  l,144
        ld  [hl],a
        ld  l,0
        inc h
    ENDR
    ret

; ---------------------------------------------------------------------------
; Input: A / RIGHT = next song, LEFT = previous song, B / DOWN = next scene,
; UP = previous scene, SELECT = automatic scene change on/off

ReadInput:
    ld  a,$20                   ; direction keys
    ldh [rP1],a
    ldh a,[rP1]
    ldh a,[rP1]
    cpl
    and $0F
    swap a
    ld  b,a
    ld  a,$10                   ; buttons
    ldh [rP1],a
    REPT 6
        ldh a,[rP1]             ; read a few times to let the lines settle
    ENDR
    cpl
    and $0F
    or  b
    ld  b,a                     ; b = held: down up left right start select B A
    ld  a,$30
    ldh [rP1],a
    ld  a,[PrevKeys]
    cpl
    and b
    ld  c,a                     ; c = newly pressed
    ld  a,b
    ld  [PrevKeys],a

    ld  a,c
    and %00010001               ; A, RIGHT
    jr  nz,.next_song
    bit 5,c                     ; LEFT
    jr  nz,.prev_song
    ld  a,[SceneState]          ; scene keys only while no fade runs
    cp  ST_RUN
    ret nz
    ld  a,c
    and %10000010               ; B, DOWN
    jr  nz,.next_scene
    bit 6,c                     ; UP
    jr  nz,.prev_scene
    bit 2,c                     ; SELECT
    ret z
    ld  a,[AutoScene]
    xor 1
    ld  [AutoScene],a
    ld  hl,SceneTimer
    xor a
    ld  [hl+],a
    ld  [hl],a
    ret
.next_scene
    ld  a,[Scene]
    inc a
    cp  NUM_SCENES
    jp  c,RequestScene
    xor a
    jp  RequestScene
.prev_scene
    ld  a,[Scene]
    and a
    jr  nz,.prev_scene_ok
    ld  a,NUM_SCENES
.prev_scene_ok
    dec a
    jp  RequestScene

.prev_song
    di
    ld  a,[Song]
    and a
    jr  nz,.prev
    ld  a,NUM_SONGS
.prev
    dec a
    jr  .play
.next_song
    di
    ld  a,[Song]
    inc a
    cp  NUM_SONGS
    jr  c,.play
    xor a
.play
    call TpPlaySong
    ei
    ret

; ---------------------------------------------------------------------------
; Song name line: "NAME8CHR     NN/MM", rebuilt when the song changes

CheckSongChange:
    ld  a,[Song]
    ld  b,a
    ld  a,[ShownSong]
    cp  b
    ret z
    ld  a,b
    ld  [ShownSong],a

    ld  l,b                     ; hl = SongNames + song * 8
    ld  h,0
    add hl,hl
    add hl,hl
    add hl,hl
    ld  de,SongNames
    add hl,de
    ld  de,NameBuf
    ld  c,8
.name
    ld  a,[hl+]
    ld  [de],a
    inc de
    dec c
    jr  nz,.name
    xor a
    REPT 5
        ld  [de],a
        inc de
    ENDR
    ld  a,b
    inc a
    call PutDec2
    ld  a,'/'
    ld  [de],a
    inc de
    ld  a,NUM_SONGS
    call PutDec2

    ld  a,1
    ld  [NameDirty],a
    ld  [SongChanged],a
    ; new song: meters start from silence
    di
    xor a
    ld  hl,VizVol
    REPT 8                      ; VizVol + VizNewNote
        ld  [hl+],a
    ENDR
    ei
    ld  hl,ChanState
    ld  bc,ChanStateEnd - ChanState
    jp  MemFill

; a = 0..99 -> two digit tiles at [de], de += 2
PutDec2:
    ld  c,0
.tens
    cp  10
    jr  c,.ones
    sub 10
    inc c
    jr  .tens
.ones
    push af
    ld  a,c
    add FONT_0
    ld  [de],a
    inc de
    pop af
    add FONT_0
    ld  [de],a
    inc de
    ret

; VBlank (or LCD off): the name line from NameBuf
CopyName:
    xor a
    ld  [NameDirty],a
    ld  hl,NameBuf
    ld  de,SCRN + NAME_ROW * 32 + NAME_COL
    REPT NAME_LEN
        ld  a,[hl+]
        ld  [de],a
        inc e
    ENDR
    ret

IF DEBUG_CPU
; CPU load on the name line: "C.. S.. M.. L.." = longest common part and
; scene part of the main loop, most player time in one frame (all in DIV
; ticks of 64 cycles; a frame is 274), frames late while no scene change ran
DebugCpu:
    ldh a,[rDIV]
    ld  hl,DbgMid
    sub [hl]
    ld  b,a                     ; b = ticks for the scene part
    ld  a,[hl]
    ld  hl,DbgStart
    sub [hl]
    ld  c,a                     ; c = ticks for the common part
    ldh a,[hVbl]
    ld  hl,DbgVbl
    cp  [hl]
    jr  z,.in_time
    ld  a,[SceneState]
    cp  ST_RUN
    jr  nz,.in_time
    ld  hl,LateCount
    inc [hl]
.in_time
    ld  hl,DbgMax
    ld  a,c
    cp  [hl]
    jr  c,.no_cmax
    ld  [hl],a
.no_cmax
    inc hl
    ld  a,b
    cp  [hl]
    jr  c,.no_smax
    ld  [hl],a
.no_smax
    ld  a,[Frame]
    and 31
    ret nz
    ld  de,NameBuf
    ld  hl,DbgMax
    ld  a,'C'
    call .item
    ld  a,'S'
    call .item
    ld  a,'M'
    call .item
    ld  a,[LateCount]
    ld  [hl],a
    ld  a,'L'
    call .item
    ld  hl,DbgMax
    xor a
    ld  [hl+],a
    ld  [hl+],a
    ld  [hl+],a
    ld  [hl],a
    inc a
    ld  [NameDirty],a
    ret
.item                           ; a = letter, [hl+] = value: "Lxx "
    ld  [de],a
    inc de
    ld  a,[hl+]
    call PutHex
    xor a
    ld  [de],a
    inc de
    ret
PutHex:
    push af
    swap a
    call .digit
    pop af
.digit
    and $0F
    cp  10
    jr  c,.num
    add 'A' - 10
    jr  .put
.num
    add FONT_0
.put
    ld  [de],a
    inc de
    ret
ENDC

; ---------------------------------------------------------------------------
; Channel levels from the player's register shadow

; Hardware envelope of PU1/PU2/NOI: the player hook (VizOnWrite) sets the
; volume on note triggers and envelope writes; here we add the automatic
; steps, one every <pace> frames (hardware: every pace/64 s).
; \1 = channel slot, \2 = NRx2 register
MACRO ENV_STEP
    ld  a,[VizNewNote + \1]     ; new note: restart the envelope timer
    and a
    jr  z,.running\@
    xor a
    ld  [VizNewNote + \1],a
    ld  [EnvCnt + \1],a
.running\@:
    ld  a,[VizRegs + \2]
    and $07                     ; pace 0 = no automatic envelope
    jr  z,.done\@
    ld  b,a
    ld  a,[VizOn + \1]          ; (a channel that is off stays silent)
    and a
    jr  z,.done\@
    ld  a,b
    ld  b,a
    ld  a,[EnvCnt + \1]
    inc a
    cp  b
    jr  c,.store\@
    ld  a,[VizRegs + \2]
    bit 3,a                     ; direction: 1 = up
    ld  a,[VizVol + \1]
    jr  z,.down\@
    cp  15
    jr  z,.reset\@
    inc a
    jr  .set\@
.down\@:
    and a
    jr  z,.reset\@
    dec a
.set\@:
    ld  [VizVol + \1],a
.reset\@:
    xor a
.store\@:
    ld  [EnvCnt + \1],a
.done\@:
ENDM

; VBlank ISR (not inside the player): note triggers, envelope steps, volumes.
; One channel at a time with interrupts off (they share VizVol with the
; player); a waiting music tick runs in between.
MACRO LEVELS_CHANNEL ; channel, NRx2 (0 = WAV: no envelope)
    di
    ld  a,[TrigAcc + \1]
    ld  hl,VizNewNote + \1
    or  [hl]
    ld  [TrigAcc + \1],a
    IF \2
        ENV_STEP \1, \2
        ld  a,[VizVol + \1]
        ld  [Vol + \1],a
    ELSE
        xor a
        ld  [VizNewNote + \1],a
    ENDC
    ei
    nop
ENDM
LevelsVBlank:
    LEVELS_CHANNEL 0, $12       ; PU1
    LEVELS_CHANNEL 1, $17       ; PU2
    LEVELS_CHANNEL 2, 0         ; WAV
    LEVELS_CHANNEL 3, $21       ; NOI
    di
    ret

; a = sample: b = min(b, a), c = max(c, a)
MACRO MINMAX
    cp  b
    jr  nc,.not_min\@
    ld  b,a
.not_min\@:
    cp  c
    jr  c,.not_max\@
    ld  c,a
.not_max\@:
ENDM

; Main loop: Disp (shown level 0-15), Peak, Trig (note started this frame),
; Pulse (level at the last trigger, falling), Energy (sum) and Beat
UpdateLevels:
    di
    ld  hl,TrigAcc
    ld  de,Trig
    REPT 4
        ld  a,[hl]
        ld  [de],a
        xor a
        ld  [hl+],a
        inc de
    ENDR
    ei

    ; WAV: loudness = peak-to-peak of the 32 samples in wave RAM (synth waveform
    ; or the current drum-kit chunk; scanned when it changed, at most every 4th
    ; frame), scaled by NR32's output level, while the DAC (NR30 bit 7) is on
    ld  a,[Frame]
    and 3
    jr  nz,.wav_scanned
    ld  hl,VizNewWave
    ld  a,[hl]
    and a
    jr  z,.wav_scanned
    ld  [hl],0
    ld  hl,VizRegs + $30
    ld  bc,$0F00                ; b = min, c = max
    ld  e,16
.wav_byte
    ld  a,[hl+]
    ld  d,a
    swap a
    and $0F
    MINMAX
    ld  a,d
    and $0F
    MINMAX
    dec e
    jr  nz,.wav_byte
    ld  a,c
    sub b                       ; 0..15
    jr  nc,.wav_amp
    xor a
.wav_amp
    ld  [WavAmp],a
.wav_scanned
    ld  a,[VizRegs + $1A]
    bit 7,a
    ld  a,0
    jr  z,.wav_set
    ld  a,[VizRegs + $1C]
    swap a
    rra
    and 3                       ; NR32 bits 6-5: 0 = mute, 1 = 100%, 2 = 50%, 3 = 25%
    jr  z,.wav_set
    ld  c,a
    ld  a,[WavAmp]
.wav_shift                      ; shift right 0, 1 or 2 times
    dec c
    jr  z,.wav_set
    srl a
    jr  .wav_shift
.wav_set
    ld  [Vol + 2],a

    ; shown level: muted if sound is off (NR52) or the channel is panned nowhere (NR51)
    ld  a,[VizRegs + $26]
    bit 7,a
    ld  c,0
    jr  z,.pan
    ld  a,[VizRegs + $25]
    ld  c,a
.pan
    FOR CH, 4
        ld  a,c
        and $11 << CH
        jr  z,.mute\@           ; a = 0
        ld  a,[Vol + CH]
.mute\@:
        ld  [Disp + CH],a
    ENDR

    ; peak hold: jump up at once, hold ~2/3 s, then fall one step per 4 frames
    FOR CH, 4
        ld  a,[Disp + CH]
        ld  b,a
        ld  a,[Peak + CH]
        cp  b
        jr  z,.raise\@
        jr  nc,.fall\@
.raise\@:
        ld  a,b
        ld  [Peak + CH],a
        ld  a,40
        ld  [PeakHold + CH],a
        jr  .peak_done\@
.fall\@:
        ld  a,[PeakHold + CH]
        and a
        jr  z,.drop\@
        dec a
        ld  [PeakHold + CH],a
        jr  .peak_done\@
.drop\@:
        ld  a,[Peak + CH]
        dec a
        ld  [Peak + CH],a
        ld  a,3
        ld  [PeakHold + CH],a
.peak_done\@:
    ENDR

    ; pulse: a note start lights it at the channel's level, then it fades
    FOR CH, 4
        ld  a,[Pulse + CH]
        and a
        jr  z,.p0\@
        dec a
.p0\@:
        ld  b,a
        ld  a,[Trig + CH]
        and a
        jr  z,.pset\@
        ld  a,[Disp + CH]
        cp  b
        jr  nc,.pset2\@
.pset\@:
        ld  a,b
.pset2\@:
        ld  [Pulse + CH],a
    ENDR

    ; energy = sum of levels (0-60); a jump of 8 or more is a beat
    ld  hl,Disp
    ld  a,[hl+]
    add [hl]
    inc hl
    add [hl]
    inc hl
    add [hl]
    ld  b,a
    ld  a,[Energy]
    ld  c,a
    ld  a,b
    ld  [Energy],a
    xor a
    ld  [Beat],a
    ld  a,[BeatGap]
    and a
    jr  z,.beat_ok
    dec a
    ld  [BeatGap],a
    ret
.beat_ok
    ld  a,b
    sub c
    ret c
    cp  8
    ret c
    ld  [Beat],a
    ld  a,8                     ; at most one beat per 8 frames
    ld  [BeatGap],a
    ret

; ---------------------------------------------------------------------------
; Helpers

; returns a pseudo-random a; preserves bc, de, hl
Random::
    push bc
    ld  a,[Seed]
    ld  b,a
    add a
    add a
    add b
    inc a                       ; seed * 5 + 1
    ld  [Seed],a
    swap a                      ; use the better high bits
    ld  b,a
    ldh a,[rDIV]
    xor b
    pop bc
    ret

; copy bc bytes from de to hl (not VRAM while the LCD is on)
MemCopy::
    ld  a,[de]
    ld  [hl+],a
    inc de
    dec bc
    ld  a,b
    or  c
    jr  nz,MemCopy
    ret

; fill bc bytes at hl with a (not VRAM while the LCD is on)
MemFill::
    ld  d,a
.loop
    ld  a,d
    ld  [hl+],a
    dec bc
    ld  a,b
    or  c
    jr  nz,.loop
    ret

; VRAM while the LCD runs: wait until it is not drawing (mode 0 or 1; mode 2
; follows at worst, VRAM is free then too) and write 2 bytes. bc must be even.
; copy bc bytes from de to hl
VramCopy::
    di
.wait
    ldh a,[rSTAT]
    and 2
    jr  nz,.wait
    ld  a,[de]
    inc de
    ld  [hl+],a
    ld  a,[de]
    inc de
    ld  [hl+],a
    ei
    dec bc
    dec bc
    ld  a,c
    and a
    jr  nz,VramCopy
    or  b
    ret z
    call VizCatchUpKeep         ; every 256 bytes
    jr  VramCopy

; fill bc bytes at hl with e
VramFill::
    di
.wait
    ldh a,[rSTAT]
    and 2
    jr  nz,.wait
    ld  a,e
    ld  [hl+],a
    ld  [hl+],a
    ei
    dec bc
    dec bc
    ld  a,c
    and a
    jr  nz,VramFill
    or  b
    ret z
    call VizCatchUpKeep         ; every 256 bytes
    jr  VramFill

; [hl] = a; preserves bc, de, hl
VramPut::
    push af
    di
.wait
    ldh a,[rSTAT]
    and 2
    jr  nz,.wait
    pop af
    ld  [hl],a
    ei
    ret

; de = tile set (gfx bank): runs of count, VRAM address, count * 16 bytes
LoadTiles::
    UI_BANK GfxCommon
.run
    ld  a,[de]
    inc de
    and a
    jr  z,.done
    ld  l,a
    ld  h,0
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld  b,h
    ld  c,l
    ld  a,[de]
    inc de
    ld  l,a
    ld  a,[de]
    inc de
    ld  h,a
    call VramCopy
    jr  .run
.done
    UI_BANK SinTab
    ret

DmaRom:                         ; copied to HRAM
LOAD "oam_dma", HRAM
hOAMDMA::
    ld  a,HIGH(ShadowOAM)
    ldh [rDMA],a
    ld  a,40
.wait
    dec a
    jr  nz,.wait
    ret
ENDL
DmaRomEnd:

INCLUDE "gfx_data.inc"

; ---------------------------------------------------------------------------
; RAM

SECTION "ui_vars", WRAM0
VarsStart:
Frame::      ds 1               ; +1 per frame drawn
Seed:        ds 1
PrevKeys:    ds 1
ShownSong:   ds 1
SongChanged:: ds 1              ; set on a new song; scenes may clear it
NameDirty::  ds 1
Scene::      ds 1
NextScene:   ds 1
SceneState:: ds 1
FadePos:     ds 1
FadeLevel::  ds 1
AutoScene:   ds 1
SceneTimer:  ds 2
SceneUpdatePtr: ds 2
ObpBase0::   ds 1               ; sprite palettes before fading
ObpBase1::   ds 1
RasterStart:: ds 1              ; first line with its own raster values (1-143)
IF DEBUG_CPU
LateCount:   ds 1
DbgStart:    ds 1
DbgMid:      ds 1
DbgVbl:      ds 1
DbgMax:      ds 5               ; common, scene, music, (late)
ENDC
TrigAcc:     ds 4               ; written by the VBlank ISR
ChanState:                      ; per channel: PU1 PU2 WAV NOI
Vol:         ds 4
EnvCnt:      ds 4
Disp::       ds 4               ; shown level 0-15
Peak::       ds 4
PeakHold:    ds 4
Trig::       ds 4               ; 1 = note started this frame
Pulse::      ds 4               ; level at the last note start, -1 per frame
Energy::     ds 1               ; sum of Disp, 0-60
Beat::       ds 1               ; > 0 on a beat: the jump in energy
BeatGap:     ds 1
ChanStateEnd:
WavAmp:      ds 1               ; peak-to-peak of the wave in VizRegs, 0-15 (stays on a new song)
NameBuf::    ds NAME_LEN
VarsEnd:

SECTION "shadow_oam", WRAM0, ALIGN[8]
ShadowOAM::  ds 160

SECTION "raster", WRAMX[RASTER_A]
RasterTables: ds $800           ; RASTER_A, RASTER_B: SCX, SCY, BGP, LCDC pages

SECTION "raster_resume", WRAMX, ALIGN[8]
RasterResume:: ds 256           ; per line with LCDC_STOP: next run's first line

SECTION "hram", HRAM
hReady::     ds 1               ; main loop: back buffer complete
hFront::     ds 1               ; high byte of the shown raster buffer
hBack::      ds 1               ; ... and of the one being drawn
hUiBank::    ds 1               ; ROM bank the UI uses
hInTick:     ds 1               ; > 0: the player or TpVizUpdate is running
hVbl:        ds 1               ; +1 per VBlank
IF DEBUG_CPU
hDbgT0:      ds 1
hDbgMusic:   ds 1
ENDC
hObp0:       ds 1
hObp1:       ds 1
hSceneVBlank: ds 3              ; jp <scene's VBlank routine>
