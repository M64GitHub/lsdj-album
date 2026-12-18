; timedplay: plays LSDj register logs (tools/timedpack.py) at the times LSDj
; wrote them, to one timer step (64 cycles). Part of lsdj-album.
;
; Scheduler: TMA = 0, so TIMA counts 64-cycle steps (TAC = $06) since the
; current write group was due. After a group, TIMA -= steps until the next
; one: it overflows exactly when that group is due, or, when that time has
; passed already (we were late), the next group plays at once. Lateness delays
; a group but never the ones after it. TIMA is rewritten right after it
; stepped: a step in between would be lost, and every later group with it.
;
; TP_ALBUM (rgbasm -D TP_ALBUM): the album's timer ISR calls TpTick with
; interrupts on (timer masked in IE). The player turns them off only for a
; few cycles at a time and goes on to the next song at the end of one. The
; visualizer (viz.s) hears about the writes later: TpTick only queues where
; each group starts, the main loop replays them (TpVizUpdate), so the music
; never waits for the visualizer. Without TP_ALBUM (the bare test ROM,
; tools/timedtest.s) TpTick runs with interrupts off and the song loops.
;
; SPDX-License-Identifier: GPL-2.0-or-later

DEF TP_END      EQU $00
DEF TP_BANK     EQU $01
DEF TP_STOP     EQU $02
DEF TP_RELOAD   EQU $03
DEF TP_WAIT     EQU $04
DEF TP_BURST    EQU $05

SECTION "timedplay", ROM0

; Starts song a. Call with interrupts off: sets up and starts the timer.
; SIDE EFFECTS: trashes af
TpPlaySong::
    IF DEF(TP_ALBUM)
        push af
        xor a                   ; the visualizer queue starts empty (RAM is
        ld  [TpVizHead],a       ; random at power-on). Not when TpTick goes on
        ld  [TpVizTail],a       ; to the next song: TpVizUpdate may be running
        pop af
    ENDC
TpStartSong:
    push bc
    push hl
    ld  [Song],a
    ld  l,a
    ld  h,0
    add hl,hl
    add hl,hl
    ld  bc,SongLocations
    add hl,bc
    ld  a,[hl+]
    ld  [TpBank],a
    ld  a,[hl+]
    ld  [TpBank+1],a
    ld  a,[hl+]
    ld  [TpPtr],a
    ld  a,[hl]
    ld  [TpPtr+1],a
    xor a
    ldh [$FF26],a       ; sound off, as LSDj starts a song (also resets the duty positions)
    ldh [$FF06],a       ; TMA = 0
    ld  a,$FE
    ldh [$FF05],a       ; the first group is due in ~2 steps
    ld  a,$06           ; timer on, 65536 Hz: one step = 64 cycles
    ldh [$FF07],a
    pop hl
    pop bc
    ret

; One timer overflow: plays the group that is due, and any that are overdue.
; SIDE EFFECTS: trashes af, changes the ROM bank
TpTick::
    push bc
    push de
    push hl
.group:
    IF DEF(TP_DEBUG)
        ldh a,[$FF05]           ; debug: lateness (steps) to the unused NR register $FF27
        ldh [$FF27],a
    ENDC
    ld  a,[TpBank+1]
    ld  [$3000],a
    ld  a,[TpBank]
    ld  [$2000],a
    ld  a,[TpPtr]
    ld  l,a
    ld  a,[TpPtr+1]
    ld  h,a
    IF DEF(TP_ALBUM)
        ld  a,[hl]
        and a
        call nz,TpVizQueue      ; (an empty group has nothing for the visualizer)
    ENDC
.tok:
    ld  a,[hl+]
    bit 7,a
    jr  z,.cmd
    and $7F             ; n register writes
    ld  b,a
.write:
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ldh [c],a
    dec b
    jr  nz,.write
    jr  .tok

.cmd:
    or  a
    jr  z,.end
    dec a
    jr  z,.next_bank
    dec a
    jp  z,.stop
    dec a
    jp  z,.reload
    dec a
    jr  z,.wait_for
                        ; TP_BURST reg n values: n writes to one register
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ld  b,a
.burst:
    ld  a,[hl+]
    ldh [c],a
    dec b
    jr  nz,.burst
    jr  .tok
.wait_for:              ; TP_WAIT n: until TIMA (steps since this group was due) >= n
    ld  a,[hl+]
    ld  b,a
    ldh a,[$FF05]
.wait:
    ld  c,a
    cp  b
    jr  nc,.tok         ; its time has come (or passed)
    ldh a,[$FF05]
    cp  c
    jr  nc,.wait        ; (TIMA ran over 255: we are very late, go on)
    jr  .tok

.next_bank:
    ld  hl,TpBank
    inc [hl]
    jr  nz,.same_hi
    inc hl
    inc [hl]
.same_hi:
    ld  a,[TpBank+1]
    ld  [$3000],a
    ld  a,[TpBank]
    ld  [$2000],a
    ld  hl,$4000
    jr  .tok

.end:                   ; the next group is due b steps after this one
    ld  a,[hl+]
    ld  b,a
    ld  a,l
    ld  [TpPtr],a
    ld  a,h
    ld  [TpPtr+1],a
    IF DEF(TP_ALBUM)
        di              ; (<= ~30 M-cycles: the wait is one step at most)
    ENDC
    ldh a,[$FF05]       ; TIMA: steps since this group was due
    ld  c,a
.sync:                  ; rewrite it right after it stepped (a step in between would be lost)
    ldh a,[$FF05]
    cp  c
    jr  z,.sync
    sub b               ; - steps to the next: < 0 = still to come
    ldh [$FF05],a       ; TIMA now counts from the next group's due time
    IF DEF(TP_ALBUM)
        ei
    ENDC
    jp  nc,.group       ; due already: play it now
    pop hl
    pop de
    pop bc
    ret

.stop:                  ; end of the song
    ld  a,[Song]
    IF DEF(TP_ALBUM)
        inc a           ; the next one, after the last the first
        cp  (SongLocationsEnd - SongLocations) / 4
        jr  c,.next_song
        xor a
.next_song:
    ENDC
    call TpStartSong
    pop hl
    pop de
    pop bc
    ret

.reload:                ; LSDj 9.x wave reload, written with LSDj's spacing
    ld  a,[hl+]
    ld  e,a
    ld  a,[hl+]
    ld  d,a             ; de = wave number
    ld  a,[hl+]
    ldh [$FF25],a       ; NR51: wave channel muted
    xor a
    ldh [$FF1A],a       ; NR30 off: wave RAM may be written
    push hl
    call TpWaveAddr
    ld  c,$30
    REPT 16
        ld  a,[hl+]
        ldh [c],a
        inc c
    ENDR
    ld  a,[TpBank+1]
    ld  [$3000],a
    ld  a,[TpBank]
    ld  [$2000],a
    pop hl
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
    ldh [$FF1A],a
    IF DEF(TP_ALBUM)
        di              ; trigger to real pitch: 48 cycles, as LSDj (68)
    ENDC
    ld  a,[TpTmp]
    ldh [$FF1D],a
    ld  a,b
    ldh [$FF1E],a
    ld  a,c
    ldh [$FF25],a
    ld  a,d
    ldh [$FF1D],a
    ld  a,e
    ldh [$FF1E],a
    IF DEF(TP_ALBUM)
        ei
    ENDC
    jp  .tok

; a = ROM bank of wave de (TP_WAVE_BANK + de / 1024)
TpWaveBank:
    ld  a,d
    srl a
    srl a
    add LOW(TP_WAVE_BANK)
    ret

; hl = wave de (16 bytes), its bank mapped. TRASHES af
TpWaveAddr:
    call TpWaveBank
    ld  [$2000],a
    xor a
    ld  [$3000],a
    ld  a,d             ; address $4000 + (de % 1024) * 16
    and 3
    ld  h,a
    ld  l,e
    add hl,hl
    add hl,hl
    add hl,hl
    add hl,hl
    ld  a,h
    or  $40
    ld  h,a
    ret

    IF DEF(TP_ALBUM)
; viz: remember where the group starts (TpBank/TpPtr) for TpVizUpdate. A full
; queue drops it (the visualizer misses a few writes). Preserves hl.
TpVizQueue:
        ld  a,[TpVizHead]
        ld  e,a
        add 4
        ld  c,a                 ; c = head after this entry
        ld  a,[TpVizTail]
        cp  c
        ret z                   ; full
        ld  d,HIGH(TpVizQ)
        ld  a,[TpBank]
        ld  [de],a
        inc e
        ld  a,[TpBank+1]
        ld  [de],a
        inc e
        ld  a,[TpPtr]
        ld  [de],a
        inc e
        ld  a,[TpPtr+1]
        ld  [de],a
        ld  a,c
        ld  [TpVizHead],a       ; only now the entry counts
        ret

; Main loop, once per frame: replay the groups played since the last call
; into the visualizer (VizOnWrite per register, in order). Banks: sets hUiBank
; before switching, so a music tick in between puts back the right one; the
; UI's bank is mapped again at the end. SIDE EFFECTS: trashes af, bc, de, hl
TpVizUpdate::
        ldh a,[hUiBank]
        push af
.next:
        ld  a,[TpVizTail]
        ld  l,a
        ld  a,[TpVizHead]
        cp  l
        jr  z,.done
        ld  h,HIGH(TpVizQ)
        ld  a,[hl+]
        ld  [TpVizBank],a
        inc l                   ; (banks < 256)
        ld  a,[hl+]
        ld  [TpVizPtr],a
        ld  a,[hl+]
        ld  [TpVizPtr+1],a
        ld  a,l
        ld  [TpVizTail],a       ; copied: the slot may be reused
        call TpVizGroup
        jr  .next
.done:
        pop af
        ldh [hUiBank],a
        ld  [$2000],a
        xor a
        ld  [$3000],a
        ret

; one group (TpVizBank/Ptr up to its end) into the visualizer
TpVizGroup:
        call .map
.tok:
        ld  a,[hl+]
        bit 7,a
        jr  z,.cmd
        and $7F
        ld  b,a
.write:
        ld  a,[hl+]
        ld  c,a
        ld  a,[hl+]
        call VizOnWrite
        dec b
        jr  nz,.write
        jr  .tok
.cmd:
        or  a
        ret z                   ; end of group
        dec a
        jr  z,.next_bank
        dec a
        ret z                   ; end of song
        dec a
        jr  z,.reload
        dec a
        jr  nz,.burst
        inc hl                  ; TP_WAIT n: nothing for the visualizer
        jp  .tok
.burst:                         ; TP_BURST reg n values: the visualizer's burst
        ld  a,[hl+]
        ld  c,a
        ld  a,[hl+]
        ld  b,a
        ld  d,h
        ld  e,l                 ; de = the values
        push bc
        call VizBurst
        pop bc
        ld  a,l                 ; hl += n
        add b
        ld  l,a
        adc h
        sub l
        ld  h,a
        jp  .tok
.reload:
        ld  a,[hl+]             ; wave reload: the writes TpTick made
        ld  e,a
        ld  a,[hl+]
        ld  d,a
        ld  a,[hl+]
        ld  c,$25
        call VizOnWrite
        xor a
        ld  c,$1A
        call VizOnWrite
        push hl
        call TpWaveBank
        ldh [hUiBank],a
        call TpWaveAddr
        ld  de,VizRegs + $30
        ld  b,16
.wave:
        ld  a,[hl+]
        ld  [de],a
        inc e
        dec b
        jr  nz,.wave
        call .map_bank
        pop hl
        ld  a,$80
        ld  c,$1A
        call VizOnWrite
        ld  a,[hl+]
        ld  c,$1D
        call VizOnWrite
        ld  a,[hl+]
        ld  c,$1E
        call VizOnWrite
        ld  a,[hl+]
        ld  c,$25
        call VizOnWrite
        ld  a,[hl+]
        ld  c,$1D
        call VizOnWrite
        ld  a,[hl+]
        ld  c,$1E
        call VizOnWrite
        jp  .tok
.next_bank:
        ld  hl,TpVizBank
        inc [hl]
        ld  a,LOW($4000)
        ld  [TpVizPtr],a
        ld  a,HIGH($4000)
        ld  [TpVizPtr+1],a
        call .map
        jp  .tok
.map:                           ; hl = TpVizPtr, its bank mapped
        ld  a,[TpVizPtr]
        ld  l,a
        ld  a,[TpVizPtr+1]
        ld  h,a
.map_bank:
        ld  a,[TpVizBank]
        ldh [hUiBank],a         ; a music tick puts this one back
        ld  [$2000],a
        xor a
        ld  [$3000],a
        ret
    ENDC


SECTION "timedplay_ram", WRAM0

Song::                  ; the song playing (the UI shows it)
    ds  1
TpBank:
    ds  2
TpPtr:
    ds  2
TpTmp:
    ds  1
    IF DEF(TP_ALBUM)
TpVizBank:              ; TpVizUpdate's position
        ds  1
TpVizPtr:
        ds  2
TpVizHead:              ; queue: TpTick adds at head, TpVizUpdate takes at tail
        ds  1
TpVizTail:
        ds  1

SECTION "timedplay_vizq", WRAM0, ALIGN[8]
TpVizQ:                 ; 64 x (bank, bank hi, address)
        ds  256
    ENDC
