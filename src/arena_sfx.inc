; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; arena_sfx.inc - the arena's sound on the SID, shared by both displays
; (included by arena_core.inc). The display calls sfx_init once and
; sfx_frame every frame. It only reads the game state, keeping its own copy
; of what it last saw to find what changed, so lockstep is untouched.
;
; Voice 1: shots (this machine's ship's, and others' on the screen) and the
;          respawn sweep
; Voice 2: explosions (on the screen or within a screen of it)
; Voice 3: the thrust (noise while this machine's ship thrusts), and the
;          beeps: the menu's moves and choices, the lobby's countdown, GO,
;          and the end of a round (a rising sweep for a win, falling else)
; Over the menu the game behind it is silent.

.code
SID        = $D400
FX_SHOT    = 0                          ; effects: the rows of the fx_ tables
FX_BOOM    = 1
FX_SPAWN   = 2
FX_MOVE    = 3
FX_PICK    = 4
FX_COUNT   = 5
FX_GO      = 6
FX_WIN     = 7
FX_LOSE    = 8

sfx_init:
        ldx #$18
        lda #0
:       sta SID,x
        dex
        bpl :-
        sta sf_t
        sta sf_t + 1
        sta sf_t + 2
        sta sf_thr
        sta sf_beep
        sta sf_started
        sta sf_sec
        lda #$08                        ; pulse width 50% on all three
        sta SID + 3
        sta SID + 7 + 3
        sta SID + 14 + 3
        lda #15
        sta SID + $18
        lda #$FF
        sta sf_over
.if .defined(MENU)
        sta sf_msel
        sta sf_mscr
.endif
        ; fall through
sf_snap:                                ; what the state is now
        ldx #PLAYERS - 1
:       lda s_cool,x
        sta sf_cool,x
        lda s_dead,x
        sta sf_dead,x
        lda s_inv,x
        sta sf_inv,x
        dex
        bpl :-
        rts

sfx_frame:
.if .defined(MENU)
        lda mode
        bne @game
        lda msel                        ; the menu: a click when the choice moves,
        cmp sf_msel
        beq :+
        sta sf_msel
        ldy #FX_MOVE
        jsr sf_beep3
:       lda mscr                        ; another when the screen changes
        cmp sf_mscr
        beq :+
        sta sf_mscr
        ldy #FX_PICK
        jsr sf_beep3
:       lda #0                          ; the bots' game: silent
        sta sf_want
        lda over
        sta sf_over
        jsr sf_snap
        jmp sf_run
@game:  lda #$FF
        sta sf_msel
        sta sf_mscr
.endif
.if .defined(NET)
        lda sf_beep                     ; the lobby's countdown (on_lobby)
        beq :+
        lda #0
        sta sf_beep
        ldy #FX_COUNT
        jsr sf_beep3
:       lda started                     ; the game starts: GO
        cmp sf_started
        beq :+
        sta sf_started
        tax
        beq :+
        ldy #FX_GO
        jsr sf_beep3
:
.endif
        ldx #PLAYERS - 1
@e:     stx cur
        lda present
        and bit_of,x
        beq @enext
        lda s_cool,x                    ; a shot: the cooldown went up
        cmp sf_cool,x
        beq @noshot
        bcc @noshot
        cpx me
        beq :+
        jsr sf_near
        bcs @noshot
        bne @noshot                     ; others' only when on the screen
:       ldx #0
        ldy #FX_SHOT
        jsr sf_play
        ldx cur
@noshot:
        lda s_dead,x                    ; an explosion: dead from alive
        beq @noboom
        lda sf_dead,x
        bne @noboom
        cpx me
        beq :+
        jsr sf_near                     ; others' within a screen of the edge
        bcs @noboom
:       ldx #1
        ldy #FX_BOOM
        jsr sf_play
        ldx cur
@noboom:
        cpx me                          ; this ship back: the respawn sweep
        bne @enext
        lda s_inv,x
        beq @enext
        lda sf_inv,x
        bne @enext
        ldx #0
        ldy #FX_SPAWN
        jsr sf_play
@enext: ldx cur
        dex
        bpl @e
        jsr sf_snap
        lda over                        ; the round ends: win or not
        tax
        cmp sf_over
        stx sf_over
        beq @thrust
        txa
        beq @thrust
        jsr winner                      ; Y = the winner, $FF a draw
        ldx #FX_LOSE
        cpy me
        bne :+
        ldx #FX_WIN
:       txa
        tay
        jsr sf_beep3
@thrust:                                ; this ship thrusting, alive, in a round
        lda #0
        sta sf_want
        lda over
        bne sf_run
        ldx me
        lda present
        and bit_of,x
        beq sf_run
        lda s_dead,x
        bne sf_run
        lda in,x
        and #1
        sta sf_want
        ; fall through

; sf_run: each voice's effect one frame on; voice 3 the thrust when free
sf_run:
        ldx #2
@v:     lda sf_t,x
        beq @next
        ldy sid_off,x
        dec sf_t,x
        bne :+
        lda sf_w,x                      ; its last frame: the gate off
        sta SID + 4,y
        jmp @next
:       clc                             ; the frequency slides
        lda sf_fl,x
        adc sf_dl,x
        sta sf_fl,x
        sta SID,y
        lda sf_fh,x
        adc sf_dh,x
        sta sf_fh,x
        sta SID + 1,y
@next:  dex
        bpl @v
        lda sf_t + 2                    ; voice 3 beeping: no thrust
        bne @out
        lda sf_want
        cmp sf_thr
        beq @out
        sta sf_thr
        tax
        beq @off
        lda #$10                        ; noise, low; attack 8 ms, held at 8
        sta SID + 14 + 5
        lda #$84
        sta SID + 14 + 6
        lda #$00
        sta SID + 14
        lda #$05
        sta SID + 14 + 1
        lda #$81
        sta SID + 14 + 4
        rts
@off:   lda #$80
        sta SID + 14 + 4
@out:   rts

; sf_beep3: effect Y on voice 3 (over the thrust)
sf_beep3:
        lda #0
        sta sf_thr
        ldx #2
        ; fall through
; sf_play: effect Y on voice X (0-2), from its start
sf_play:
        lda fx_t,y
        sta sf_t,x
        lda fx_fl,y
        sta sf_fl,x
        lda fx_fh,y
        sta sf_fh,x
        lda fx_dl,y
        sta sf_dl,x
        lda fx_dh,y
        sta sf_dh,x
        lda fx_w,y
        sta sf_w,x
        lda fx_ad,y
        pha
        lda fx_sr,y
        pha
        ldy sid_off,x
        lda #0                          ; the gate off, so the envelope starts again
        sta SID + 4,y
        pla
        sta SID + 6,y
        pla
        sta SID + 5,y
        lda sf_fl,x
        sta SID,y
        lda sf_fh,x
        sta SID + 1,y
        lda sf_w,x
        ora #1
        sta SID + 4,y
        rts

; sf_near: X = slot -> carry set when more than a screen beyond the
; screen's edge; else A = 0 (Z set) when it is on the screen. Keeps X.
sf_near:
        jsr ship_px
        sec
        lda tx
        sbc cam_x
        sta t0
        lda tx + 1
        sbc cam_x + 1
        sta t1
        sec
        lda t0
        sbc #<CAM_DX
        sta t0
        lda t1
        sbc #>CAM_DX
        jsr sext10
        ldy #0
        jsr arw_axis
        bcs @out
        sta sf_cx
        sec
        lda ty
        sbc cam_y
        sta t0
        lda ty + 1
        sbc cam_y + 1
        sta t1
        sec
        lda t0
        sbc #<CAM_DY
        sta t0
        lda t1
        sbc #>CAM_DY
        jsr sext10
        ldy #1
        jsr arw_axis
        bcs @out
        ldx cur
        ora sf_cx                       ; (Z: on the screen)
        clc
        rts
@out:   ldx cur
        rts

.rodata
sid_off:    .byte 0, 7, 14
;              shot   boom   spawn  move   pick   count  go     win    lose
fx_w:   .byte  $20,   $80,   $10,   $40,   $40,   $40,   $40,   $10,   $10   ; waveform
fx_ad:  .byte  $07,   $0A,   $08,   $03,   $05,   $06,   $09,   $0A,   $0A   ; attack, decay
fx_sr:  .byte  $00,   $00,   $00,   $00,   $00,   $00,   $00,   $00,   $00   ; sustain, release
fx_fl:  .byte  <$2800,<$1400,<$0C00,<$2000,<$3000,<$1A00,<$3400,<$1000,<$1800
fx_fh:  .byte  >$2800,>$1400,>$0C00,>$2000,>$3000,>$1A00,>$3400,>$1000,>$1800
fx_dl:  .byte  <-$280,<-$60, <$100, 0,     0,     0,     0,     <$80,  <-$50   ; per frame
fx_dh:  .byte  >-$280,>-$60, >$100, 0,     0,     0,     0,     >$80,  >-$50
fx_t:   .byte  10,    40,    16,    3,     6,     8,     24,    50,    50      ; frames

.bss
sf_t:     .res 3                        ; per voice: frames left (0 = free)
sf_fl:    .res 3
sf_fh:    .res 3
sf_dl:    .res 3
sf_dh:    .res 3
sf_w:     .res 3
sf_cool:  .res PLAYERS                  ; the state as last seen
sf_dead:  .res PLAYERS
sf_inv:   .res PLAYERS
sf_over:  .res 1
sf_want:  .res 1                        ; the thrust wanted, and on
sf_thr:   .res 1
sf_cx:    .res 1
sf_beep:  .res 1                        ; NET: the lobby's seconds changed
sf_started: .res 1
sf_sec:   .res 1
.if .defined(MENU)
sf_msel:  .res 1
sf_mscr:  .res 1
.endif
.code
