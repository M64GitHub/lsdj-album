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
; Inside a group, note triggers and pitch writes (TP_PAIR, the wave reload's
; trigger) wait for a TIMA step and then a counted number of M-cycles: the
; packer models the player's cycle costs and puts them at LSDj's exact cycle.
; The model counts every instruction from the timer interrupt on: keep the
; paths' cycle counts in step with tools/timedpack.py (class Model).
;
; TP_ALBUM (rgbasm -D TP_ALBUM): the album's timer ISR calls TpTick with
; interrupts on (timer masked in IE). The player turns them off only for a
; few cycles at a time and goes on to the next song at the end of one. The
; visualizer (viz.s) hears about the writes later: TpTick only queues where
; each group starts, the main loop replays them (TpVizUpdate), so the music
; never waits for the visualizer. Without TP_ALBUM (the bare test ROM,
; tools/timedtest.s) TpTick runs with interrupts off and the song loops. Both
; builds take the same number of cycles everywhere (TP_DI/TP_EI are nop in
; the bare one, TpVizQueue runs in both): one stream is exact in both.
;
; SPDX-License-Identifier: GPL-2.0-or-later

DEF TP_END      EQU $00
DEF TP_BANK     EQU $01
DEF TP_STOP     EQU $02
DEF TP_RELOAD   EQU $03
DEF TP_WAIT     EQU $04
DEF TP_BURST    EQU $05
DEF TP_PAIR     EQU $06
DEF TP_ONE      EQU $07
DEF TP_PAIR16   EQU $08

; interrupts off/on in the album, the same cycles in the bare build
MACRO TP_DI
    IF DEF(TP_ALBUM)
        di
    ELSE
        nop
    ENDC
ENDM
MACRO TP_EI
    IF DEF(TP_ALBUM)
        ei
    ELSE
        nop
    ENDC
ENDM

; until TIMA >= b (b >= 1): the steps before the last with interrupts on, the
; last one with interrupts off, so that nothing comes between seeing the step
; and the timed write after it. Read every 7 M-cycles. TRASHES af
MACRO TP_POLL
    dec b
.a\@:
    ldh a,[$FF05]
    cp  b
    jr  c,.a\@
    inc b
    TP_DI
.b\@:
    ldh a,[$FF05]
    cp  b
    jr  c,.b\@
ENDM

; waits 13 + a M-cycles (a = 0-255). TRASHES af
MACRO TP_DELAY
    srl a
    jr  c,.d1\@        ; bit 0: +1
.d1\@:
    srl a
    jr  nc,.d2\@       ; bit 1: +2
    nop
    nop
    nop
.d2\@:
    inc a
.d3\@:
    dec a               ; the rest: 4 per count
    jr  nz,.d3\@
ENDM


SECTION "timedplay", ROM0

; Starts song a. Call with interrupts off: sets up and starts the timer.
; SIDE EFFECTS: trashes af
TpPlaySong::
    push af
    xor a                       ; the visualizer queue starts empty (RAM is
    ld  [TpVizHead],a           ; random at power-on). Not when TpTick goes on
    ld  [TpVizTail],a           ; to the next song: TpVizUpdate may be running
    IF DEF(TP_ALBUM)
        ld  [TpVizWaveNew],a
    ENDC
    pop af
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
; Cycle counts (M-cycles) matter on every path: tools/timedpack.py models
; them (class Model) to put the timed writes at LSDj's cycle.
; SIDE EFFECTS: trashes af, changes the ROM bank
TpTick::
    push bc
    push de
    push hl
.group:
    IF DEF(TP_DEBUG)
        ldh a,[$FF05]           ; debug: lateness (steps) to the unused NR register $FF27,
        ldh [$FF27],a           ; the line to $FF28
        ldh a,[$FF44]
        ldh [$FF28],a
    ENDC
    ld  a,[TpBank+1]
    ld  [$3000],a
    ld  a,[TpBank]
    ld  [$2000],a
    ld  a,[TpPtr]
    ld  l,a
    ld  a,[TpPtr+1]
    ld  h,a
    ld  a,[hl]
    and a
    call nz,TpVizQueue  ; (an empty group has nothing for the visualizer)
.tok:
    ld  a,[hl+]
    bit 7,a
    jr  z,.cmd
    and $7F             ; n register writes, 11 M-cycles apart
    ld  b,a
.write:
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ldh [c],a
    dec b
    jr  nz,.write
    jr  .tok

.cmd:                   ; (the most frequent first)
    or  a
    jr  z,.end
    cp  TP_PAIR
    jr  z,.pair
    cp  TP_WAIT
    jr  z,.wait_for
    cp  TP_BURST
    jr  z,.burst
    cp  TP_RELOAD
    jp  z,.reload
    cp  TP_PAIR16
    jp  z,.pair16
    cp  TP_ONE
    jp  z,.one
    dec a
    jp  z,.next_bank
    jp  .stop

.burst:                 ; TP_BURST reg n values: n writes to one register
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ld  b,a
.burst_w:
    ld  a,[hl+]
    ldh [c],a
    dec b
    jr  nz,.burst_w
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

.end:                   ; the next group is due b steps after this one
    ld  a,[hl+]
    ld  b,a
    ld  a,l
    ld  [TpPtr],a
    ld  a,h
    ld  [TpPtr+1],a
    TP_DI               ; (<= ~30 M-cycles: the wait is one step at most)
    ldh a,[$FF05]       ; TIMA: steps since this group was due
    ld  c,a
.sync:                  ; rewrite it right after it stepped (a step in between would be lost)
    ldh a,[$FF05]
    cp  c
    jr  z,.sync
    sub b               ; - steps to the next: < 0 = still to come
    ldh [$FF05],a       ; TIMA now counts from the next group's due time
    TP_EI
    jp  nc,.group       ; due already: play it now
    pop hl
    pop de
    pop bc
    ret

.pair:                  ; TP_PAIR n d reg v1 v2: once TIMA >= n and d + 16 M-cycles
    ld  a,[hl+]         ; later reg = v1, 11 M-cycles after that reg+1 = v2
    ld  b,a             ; (a note's pitch and trigger: NRx3, NRx4)
    ld  a,[hl+]
    ld  e,a
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ld  d,a
    TP_POLL
    ld  a,e
    TP_DELAY
    ld  a,d
    ldh [c],a
    inc c
    ld  a,[hl+]
    nop                 ; 44 cycles from write to write, as in a run (and as
    nop                 ; LSDj writes NRx3, NRx4 when it changes a pitch)
    nop
    nop
    nop
    nop
    ldh [c],a
    TP_EI
    jp  .tok

.pair16:                ; TP_PAIR16 n d reg v1 v2: once TIMA >= n and d + 19
    ld  a,[hl+]         ; M-cycles later reg = v1, 4 M-cycles after that reg+1 = v2
    ld  b,a             ; (LSDj writes NR33, NR34 so when it changes the wave's pitch)
    ld  a,[hl+]
    ld  e,a
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ld  d,a
    TP_POLL
    ld  a,e
    TP_DELAY
    ld  a,[hl+]
    ld  b,a
    ld  a,d
    ldh [c],a
    inc c
    ld  a,b
    ldh [c],a
    TP_EI
    jp  .tok

.one:                   ; TP_ONE n d reg val: once TIMA >= n and d + 16 M-cycles
    ld  a,[hl+]         ; later reg = val (a pitch write or trigger on its own)
    ld  b,a
    ld  a,[hl+]
    ld  e,a
    ld  a,[hl+]
    ld  c,a
    ld  a,[hl+]
    ld  d,a
    TP_POLL
    ld  a,e
    TP_DELAY
    ld  a,d
    ldh [c],a
    TP_EI
    jp  .tok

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
    jp  .tok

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

.reload:                ; LSDj 9.x wave reload: TP_RELOAD wl wh m51 n d d33 d34 v51 r33 r34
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
    ld  a,$80
    ldh [$FF1A],a       ; NR30 on (the channel starts at the trigger, muted until then)
    ld  a,[TpBank+1]
    ld  [$3000],a
    ld  a,[TpBank]
    ld  [$2000],a
    pop hl
    ld  a,[hl+]
    ld  b,a             ; the trigger's time: TIMA >= n, then d + 23 M-cycles
    ld  a,[hl+]
    ld  e,a
    TP_POLL
    ld  a,e
    TP_DELAY
    ld  a,[hl+]
    ldh [$FF1D],a       ; NR33: a dummy, very high pitch
    ld  a,[hl+]
    ldh [$FF1E],a       ; NR34: trigger
    ld  a,[hl+]
    ldh [$FF25],a       ; NR51
    ld  a,[hl+]
    ldh [$FF1D],a
    ld  a,[hl+]
    ldh [$FF1E],a       ; the real pitch, 60 cycles after the trigger (LSDj: 68)
    TP_EI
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

; viz: remember where the group starts (TpBank/TpPtr) for TpVizUpdate (album;
; the bare build runs it too, nobody reads the queue there). A full queue
; drops it (the visualizer misses a few writes). Constant time, 51 M-cycles
; with the ret: the cycle model counts it. Preserves hl.
TpVizQueue:
    ld  a,[TpVizHead]
    ld  e,a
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
    inc e                   ; e = head after this entry
    ld  a,[TpVizTail]
    cp  e
    jr  z,.full
    ld  a,e
    ld  [TpVizHead],a       ; only now the entry counts
    ret
.full:                      ; the entry stays in the free slot, uncounted
    nop                     ; (as long as the other way)
    nop
    nop
    nop
    ret

    IF DEF(TP_ALBUM)
; Main loop, once per frame: replay the groups played since the last call
; into the visualizer (in order; VizOnWrite for the registers it analyses, the
; others are stored here; waves once at the end). Banks: sets hUiBank
; before switching, so a music tick in between puts back the right one; the
; UI's bank is mapped again at the end. SIDE EFFECTS: trashes af, bc, de, hl
; At most TP_VIZ_MAX groups per call, the rest waits for the next frame: after a
; late frame two frames of groups wait here, and replaying them all made the
; next frame late too, and so on. (Dense songs have 6-7 groups a frame for
; seconds: one per LSDj tick.) More only when the queue fills up.
DEF TP_VIZ_MAX   EQU 8
DEF TP_VIZ_FULL  EQU 44         ; from this many waiting groups on ...
DEF TP_VIZ_MAX2  EQU 16         ; ... this many
TpVizUpdate::
        ldh a,[hUiBank]
        push af
        ld  a,[TpVizTail]
        ld  l,a
        ld  a,[TpVizHead]
        sub l                   ; waiting groups * 4
        cp  TP_VIZ_MAX * 4 + 1
        jr  c,.stop
        cp  TP_VIZ_FULL * 4
        ld  a,TP_VIZ_MAX * 4
        jr  c,.stop
        ld  a,TP_VIZ_MAX2 * 4
.stop:
        add l
        ld  [TpVizStop],a
.next:
        ld  a,[TpVizTail]
        ld  l,a
        ld  a,[TpVizStop]
        cp  l
        jr  z,.done
        ld  h,HIGH(TpVizQ)
        ld  a,[hl+]
        inc l                   ; (banks < 256)
        ld  b,a
        ldh a,[hUiBank]         ; the bank mapped now (a music tick puts it back)
        cp  b
        jr  z,.mapped
        ld  a,b
        ldh [hUiBank],a
        ld  [$2000],a
        xor a
        ld  [$3000],a
.mapped:
        ld  a,[hl+]
        ld  e,a
        ld  a,[hl+]
        ld  d,a
        ld  a,l
        ld  [TpVizTail],a       ; copied: the slot may be reused
        ld  h,d
        ld  l,e
        call TpVizGroup
        jr  .next
.done:
        ld  hl,TpVizWaveNew     ; the last wave loaded, into VizRegs' wave RAM
        ld  a,[hl]
        and a
        jr  z,.no_wave
        ld  [hl],0
        ld  a,[TpVizWave]
        ld  e,a
        ld  a,[TpVizWave+1]
        ld  d,a
        call TpWaveBank
        ldh [hUiBank],a
        call TpWaveAddr
        ld  de,VizRegs + $30
        REPT 16
            ld  a,[hl+]
            ld  [de],a
            inc e
        ENDR
        ld  a,1
        ld  [VizNewWave],a
.no_wave:
        pop af
        ldh [hUiBank],a
        ld  [$2000],a
        xor a
        ld  [$3000],a
        ret

; one group (hl = its start, bank mapped) up to its end into the visualizer
TpVizGroup:
.tok:                           ; in the order of how often they come
        ld  a,[hl+]
        cp  $81                 ; one write
        jr  z,.single
        and a
        ret z                   ; end of group
        cp  TP_PAIR16
        jr  z,.pair
        cp  TP_PAIR
        jr  z,.pair
        bit 7,a
        jr  z,.cmd
        and $7F
        ld  b,a
.write:                         ; most registers are only stored: here, not in
        ld  a,[hl+]             ; VizOnWrite (busy frames have 60 writes)
        ld  e,a
        ld  d,HIGH(VizKind)
        ld  a,[de]
        and a
        jr  nz,.kind
.store:
        ld  d,HIGH(VizRegs)
        ld  a,[hl+]
        ld  [de],a
        dec b
        jr  nz,.write
        jr  .tok
.kind:
        dec a                   ; 1 = NRx2, 2 = NRx4
        jr  z,.analyse
        bit 7,[hl]              ; NRx4 without a trigger
        jr  z,.store
.analyse:
        ld  c,e
        ld  a,[hl+]
        call VizOnWrite
        dec b
        jr  nz,.write
        jr  .tok
.single:
        ld  a,[hl+]
        ld  e,a
        ld  d,HIGH(VizKind)
        ld  a,[de]
        and a
        ld  b,1
        jr  nz,.kind
        ld  d,HIGH(VizRegs)
        ld  a,[hl+]
        ld  [de],a
        jr  .tok
.pair:                          ; TP_PAIR(16) n d reg v1 v2
        inc hl
        inc hl
        ld  a,[hl+]
        ld  e,a
        ld  d,HIGH(VizRegs)
        ld  a,[hl+]
        ld  [de],a              ; NRx3: only stored
        inc e
        ld  a,[hl+]
        bit 7,a
        jr  nz,.note
        ld  [de],a              ; NRx4 without a trigger too
        jr  .tok
.note:
        ld  c,e
        call VizOnWrite         ; (preserves bc, de, hl)
        jr  .tok
.cmd:
        cp  TP_WAIT
        jr  z,.wait
        cp  TP_BURST
        jr  z,.burst
        cp  TP_ONE
        jr  z,.one
        cp  TP_RELOAD
        jr  z,.reload
        cp  TP_BANK
        jp  z,.next_bank
        ret                     ; end of song
.wait:
        inc hl                  ; TP_WAIT n: nothing for the visualizer
        jp  .tok
.one:                           ; TP_ONE n d reg val
        inc hl
        inc hl
        ld  a,[hl+]
        ld  c,a
        ld  a,[hl+]
        call VizOnWrite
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
.reload:                        ; TP_RELOAD wl wh m51 n d d33 d34 v51 r33 r34:
        ld  a,[hl+]             ; what the writes TpTick made leave behind
        ld  [TpVizWave],a       ; the wave: copied once, after the last group
        ld  a,[hl+]
        ld  [TpVizWave+1],a
        ld  a,1
        ld  [TpVizWaveNew],a
        ld  [VizNewNote+2],a    ; the reload's trigger
        inc hl
        inc hl
        inc hl
        inc hl
        inc hl
        ld  a,[hl+]
        ld  [VizRegs+$25],a
        ld  a,[hl+]
        ld  [VizRegs+$1D],a
        ld  a,[hl+]
        ld  [VizRegs+$1E],a
        ld  a,$80
        ld  [VizRegs+$1A],a
        jp  .tok
.next_bank:
        ldh a,[hUiBank]
        inc a
        ldh [hUiBank],a
        ld  [$2000],a           ; ($3000 is 0)
        ld  hl,$4000
        jp  .tok
    ENDC


SECTION "timedplay_ram", WRAM0

Song::                  ; the song playing (the UI shows it)
    ds  1
TpBank:
    ds  2
TpPtr:
    ds  2
TpVizHead:              ; queue: TpTick adds at head, TpVizUpdate takes at tail
    ds  1
TpVizTail:
    ds  1
    IF DEF(TP_ALBUM)
TpVizStop:              ; TpVizUpdate stops at this queue position
        ds  1
TpVizWave:              ; the last wave reload's wave number ...
        ds  2
TpVizWaveNew:           ; ... still to be copied
        ds  1
    ENDC

SECTION "timedplay_vizq", WRAM0, ALIGN[8]
TpVizQ:                 ; 64 x (bank, bank hi, address)
    ds  256
