; ui.inc - constants shared by main.s and scenes.s
; SPDX-License-Identifier: GPL-2.0-or-later

; --- hardware registers ---
DEF rP1   EQU $FF00
DEF rDIV  EQU $FF04
DEF rTIMA EQU $FF05
DEF rTMA  EQU $FF06
DEF rTAC  EQU $FF07
DEF rIF   EQU $FF0F
DEF rLCDC EQU $FF40
DEF rSTAT EQU $FF41
DEF rSCY  EQU $FF42
DEF rSCX  EQU $FF43
DEF rLY   EQU $FF44
DEF rLYC  EQU $FF45
DEF rDMA  EQU $FF46
DEF rBGP  EQU $FF47
DEF rOBP0 EQU $FF48
DEF rOBP1 EQU $FF49
DEF rIE   EQU $FFFF
DEF SCRN  EQU $9800

DEF IEF_VBLANK EQU 1
DEF IEF_STAT   EQU 2
DEF IEF_TIMER  EQU 4

; LCDC per scanline (keep LCDC_ON in every entry)
DEF LCDC_ON   EQU %10000001     ; LCD on, BG on
DEF LCDC_STOP EQU %01000000     ; (window map bit, unused) last line with changes
DEF LCDC_OBJ  EQU %00000010     ; sprites on
DEF LCDC_HI   EQU %00010000     ; BG tiles at $8000 (block 0: the logo)
DEF LCDC_LOGO EQU LCDC_ON | LCDC_OBJ | LCDC_HI
DEF LCDC_SCENE EQU LCDC_ON | LCDC_OBJ   ; BG tiles at $8800/$9000 (scene tiles)

DEF STAT_HBLANK EQU %00001000  ; STAT interrupt sources
DEF STAT_LYC    EQU %01000000
DEF RASTER_START EQU 255        ; LCDC page entry: the buffer's first raster line

DEF PAL_NORMAL EQU %00011011    ; colour index i -> shade 3 - i (0 = black)
DEF PAL_BLACK  EQU $FF

; --- screen layout ---
; Lines 0-62 are the logo's (its tiles: LCDC_LOGO, sway, bands). The switch to the
; scene is on line 63, black below the logo: when the music holds interrupts off,
; it comes a line late, and on line 64 that showed (the top of the song name).
DEF LOGO_LINES EQU 63
DEF NAME_ROW   EQU 8            ; song name line: map row 8 = lines 64-71
DEF NAME_COL   EQU 1
DEF NAME_LEN   EQU 18           ; 8 name + 5 blank + "NN/MM"
DEF SCENE_ROW  EQU 9            ; scenes own map rows 9-31

; --- raster tables: two buffers of 4 pages, indexed by scanline ---
DEF RASTER_A  EQU $D000
DEF RASTER_B  EQU $D400
DEF T_SCX     EQU 0             ; page offsets inside a buffer
DEF T_SCY     EQU 1
DEF T_BGP     EQU 2
DEF T_LCDC    EQU 3

DEF NUM_SCENES EQU 5
DEF MAX_STARS  EQU 32

; select ROM bank \1 for the UI (the timer ISR puts it back after the player)
MACRO UI_BANK
    ld  a,BANK(\1)
    ldh [hUiBank],a
    ld  [$2000],a
ENDM

; hl = back buffer, page \1, line \2
MACRO BACK
    ldh a,[hBack]
    IF \1 != 0
        add \1
    ENDC
    ld  h,a
    ld  l,\2
ENDM

; VBlank ISR, between pieces of VRAM work: let a waiting music tick run, then
; go to \1 if VBlank is (nearly) over (the rest waits for the next frame)
MACRO VBLANK_WINDOW
    ei
    nop                         ; (ei takes effect after the next instruction)
    di
    ldh a,[rLY]
    sub 144
    cp  152 - 144
    jp  nc,\1
ENDM
