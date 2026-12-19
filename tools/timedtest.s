; timedtest: the smallest ROM around timedplay.s (no graphics), to test the
; player against LSDj: plays song 0 forever.
; SPDX-License-Identifier: GPL-2.0-or-later

SECTION "timer_vector", ROM0[$50]
    push af
    REPT 16             ; as long as the album's TimerISR up to its call: the
        nop             ; packer's cycle model (and the stream) fit both
    ENDR
    call TpTick
    pop af
    reti

SECTION "entry", ROM0[$100]
    nop
    jp  Start
    ds  $150 - @, 0     ; header (rgbfix)

SECTION "start", ROM0
Start:
    di
    ld  sp,$E000
    ld  a,$04
    ldh [$FFFF],a       ; IE: timer only
    xor a
    call TpPlaySong
    ei
.idle:
    halt
    nop
    jr  .idle
