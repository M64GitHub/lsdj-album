; viz: what the music writes to the sound chip, for the visualizer scenes.
; Part of lsdj-album (github.com/M64GitHub/lsdj-album); was the end of
; player.s. The player calls VizOnWrite (or VizBurst) for every register
; write, after the write itself; the UI reads VizRegs/VizVol/VizNewNote.
; SPDX-License-Identifier: GPL-2.0-or-later

SECTION "viz_hooks",ROM0

; viz: record one sound register write. Runs inside LsdjTick (from the timer
; ISR, interrupts on: the raster ISR may cut in, it doesn't touch this state).
;   VizRegs[reg]   last value written (indexed by register low byte)
;   VizVol[ch]     current volume 0-15 of PU1, PU2, WAV(unused), NOI:
;                  note trigger -> initial volume from NRx2; NRx2 writes while
;                  playing -> DMG "zombie mode" (how LSDj does soft envelopes)
;   VizNewNote[ch] set on note trigger; the UI clears it
; IN: c = register ($10-$3F), a = value. Preserves bc, de, hl.
; Most writes only need storing (fast path); VizKind marks the others.
VizOnWrite::
    push hl
    ld  h,HIGH(VizKind)
    ld  l,c
    bit 0,[hl]          ; NRx2: always
    jr  nz,.slow
    bit 1,[hl]          ; NRx4: only when it starts a note
    ld  h,HIGH(VizRegs)
    jr  z,.store
    bit 7,a
    jr  nz,.slow_regs
.store
    ld  [hl],a
    pop hl
    ret
.slow
    ld  h,HIGH(VizRegs)
.slow_regs
    push de
    ld  e,[hl]          ; e = old value
    ld  [hl],a
    ld  d,a             ; d = new value
    ld  a,c
    ld  hl,VizVol
    cp  $12
    jr  z,.env
    cp  $14
    jr  z,.trig
    inc hl
    cp  $17
    jr  z,.env
    cp  $19
    jr  z,.trig
    inc hl
    cp  $1E
    jr  z,.trig_wav
    inc hl
    cp  $21
    jr  z,.env
    cp  $23
    jr  z,.trig
.done
    pop de
    pop hl
    ret

.trig_wav
    bit 7,d
    jr  z,.done
    jr  .new_note
.trig                   ; NRx4 with bit 7: note starts at NRx2's volume
    bit 7,d
    jr  z,.done
    push hl
    ld  h,HIGH(VizRegs)
    ld  a,c
    sub 2               ; NRx2 = NRx4 - 2
    ld  l,a
    ld  a,[hl]
    pop hl
    ld  e,a
    and $F8
    jr  z,.trig_vol     ; DAC off: silent (a = 0)
    ld  a,e
    swap a
    and $0F
.trig_vol
    ld  [hl],a
.new_note
    ld  de,VizNewNote - VizVol
    add hl,de
    ld  [hl],1
    jr  .done

.env                    ; NRx2 write while playing (DMG zombie mode)
    ld  a,d
    and $F8
    jr  nz,.dac_on
    ld  [hl],a          ; DAC off: silent
    jr  .done
.dac_on
    ld  a,e
    and $07
    ld  a,[hl]
    jr  nz,.old_pace
    inc a               ; old pace 0: volume + 1
    jr  .dir
.old_pace
    bit 3,e
    jr  nz,.dir
    add 2               ; old direction down: volume + 2
.dir
    push af
    ld  a,e
    xor d
    bit 3,a
    jr  z,.same_dir
    pop af              ; direction flipped: volume = 16 - volume
    cpl
    inc a
    jr  .set_vol
.same_dir
    pop af
.set_vol
    and $0F
    ld  [hl],a
    jr  .done

; viz: a burst of b writes (b >= 1) to register c, the values at de, already
; written to the sound chip. NRx2: DMG zombie mode for each value (as
; VizOnWrite, but in registers); NRx4: VizOnWrite each; others: the last value.
; Preserves hl, c.
VizBurst::
    push hl
    ld  h,HIGH(VizKind)
    ld  l,c
    ld  a,[hl]
    and a
    jr  z,.plain
    dec a
    jr  z,.env
.each
    ld  a,[de]
    inc de
    call VizOnWrite
    dec b
    jr  nz,.each
    pop hl
    ret
.plain
    ld  a,b
    dec a
    add e
    ld  e,a
    adc d
    sub e
    ld  d,a
    ld  a,[de]
    ld  h,HIGH(VizRegs)
    ld  [hl],a
    pop hl
    ret

.env                    ; channel: NR12 -> 0, NR17 -> 1, NR42 -> 3
    ASSERT HIGH(VizVol) == HIGH(VizRegs)
    ld  a,c
    ld  l,LOW(VizVol)
    cp  $12
    jr  z,.chan
    inc l
    cp  $17
    jr  z,.chan
    inc l
    inc l
.chan
    ld  a,l
    ldh [hVizTmp],a     ; VizVol[channel]
    push bc
    ld  h,HIGH(VizRegs)
    ld  a,[hl]          ; volume
    ld  l,c
    ld  c,[hl]          ; c = the register's value before
    push hl
    ld  h,a             ; h = volume, l = new value
.next                   ; LSDj's soft-envelope step "09 11 18" after an 18
    ld  a,b             ; is always volume - 1: no need to model each write
    cp  3
    jr  c,.model
    ld  a,c
    cp  $18
    jr  nz,.model
    ld  a,[de]
    cp  $09
    jr  nz,.model
    inc de
    ld  a,[de]
    cp  $11
    jr  nz,.undo1
    inc de
    ld  a,[de]
    cp  $18
    jr  nz,.undo2
    inc de
    dec h
    ld  a,h
    and $0F
    ld  h,a
    dec b
    dec b
    dec b
    jr  nz,.next
    jr  .end
.undo2
    dec de
.undo1
    dec de
.model                  ; one write, DMG zombie mode
    ld  a,[de]
    inc de
    ld  l,a
    and $F8
    jr  nz,.dac_on
    ld  h,a             ; DAC off: silent
    jr  .done_one
.dac_on
    ld  a,c
    and $07
    ld  a,h
    jr  nz,.old_pace
    inc a               ; old pace 0: volume + 1
    jr  .dir
.old_pace
    bit 3,c
    jr  nz,.dir
    add 2               ; old direction down: volume + 2
.dir
    ld  h,a
    ld  a,l
    xor c
    bit 3,a
    ld  a,h
    jr  z,.same_dir
    cpl                 ; direction flipped: volume = 16 - volume
    inc a
.same_dir
    and $0F
    ld  h,a
.done_one
    ld  c,l
    dec b
    jr  nz,.next
.end
    ld  a,h
    pop hl              ; VizRegs[register] = last value
    ld  [hl],c
    ld  b,a
    ldh a,[hVizTmp]
    ld  l,a
    ld  [hl],b          ; VizVol[channel]
    pop bc
    pop hl
    ret

SECTION "viz_kind",ROM0,ALIGN[8]
VizKind::           ; 1 = envelope register, 2 = note start register, 0 = just store
    FOR REG, $40
        IF REG == $12 || REG == $17 || REG == $21
            db  1
        ELIF REG == $14 || REG == $19 || REG == $1E || REG == $23
            db  2
        ELSE
            db  0
        ENDC
    ENDR

SECTION "viz_regs",WRAM0,ALIGN[8]

VizRegs::           ; [$00-$3F], indexed by register low byte (must be 256-aligned)
    ds  $40
VizVol::            ; PU1 PU2 WAV NOI
    ds  4
VizNewNote::        ; must follow VizVol
    ds  4

SECTION "viz_hram",HRAM
hVizTmp:            ; VizBurst
    ds  1
