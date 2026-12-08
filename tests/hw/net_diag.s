; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; net_diag.s: where an Ultimate's command interface raises its error bit
; around an empty READ (notes/arena.md, 1.1.1: on the Elite every READ after
; the first empty one failed). Runs a fixed list of network commands against
; run_net_probe.py's echo server and logs every change of the control
; register through each command's handshake.
;
; Built and run by run_net_diag.py. Results:
;   $C000 $C9 if UCI is there; $C001 $AA when done; $C002/3 trace length
;   $C100- trace: pairs (event, control register), event:
;          1 before the command bytes   2 after them    3 just after PUSH
;          4 a change while waiting     5 error bit seen 6 after CLRERR
;          7 after the reply bytes      8 after the status bytes
;          9 after DACC                 10 DACC taken    $80+n: command n starts
;   $C800 + n * $40: command n: +0 reply length, +1 reply (up to 31),
;          +$20 status (NUL-ended)

UCI_CTRL   = $DF1C
UCI_CMD    = $DF1D
UCI_RESP   = $DF1E
UCI_STAT   = $DF1F
ST_BUSY    = $01
ST_DACC    = $02
ST_ERR     = $08
ST_STATE   = $30
ST_STAT_AV = $40
ST_DATA_AV = $80
CT_PUSH    = $01
CT_DACC    = $02
CT_ABORT   = $04
CT_CLRERR  = $08
NET        = $03

RES        = $C000
TRACE      = $C100
RECS       = $C800

ptr        = $FB                ; the command
tp         = $F7                ; the trace pointer
rp         = $F9                ; the record
last       = $FD                ; the control register's last value
cnt        = $FE
n          = $02

        .include "net_cfg.inc"  ; NET_HOST, TCP_PORT, UDP_PORT

        .segment "LOADADDR"
        .word $0801
        .segment "EXEHDR"
        .word :+, 10
        .byte $9E, "2061", 0
:       .word 0

        .code
start:  sei
        ldx #0
        txa
:       sta RES,x
        sta RES + $800,x
        sta RES + $900,x
        sta RES + $A00,x
        sta RES + $B00,x
        inx
        bne :-
        lda #<TRACE
        sta tp
        lda #>TRACE
        sta tp + 1
.ifdef START_WAIT                       ; frames before the first command
        lda #START_WAIT
        jsr frames
.endif
        lda UCI_CMD
        sta RES
        cmp #$C9
        beq :+
        jmp done
:       lda #CT_ABORT | CT_CLRERR
        sta UCI_CTRL
:       lda UCI_CTRL
        and #ST_STATE
        bne :-

        lda #0
        sta n
        ldx #<c_ident                   ; 0
        ldy #>c_ident
        jsr cmd
        ldx #<c_tcp                     ; 1
        ldy #>c_tcp
        jsr cmd
        lda RECS + $40 + 1              ; the handle into the commands that need it
        sta c_read + 3
        sta c_write + 3
        sta c_close + 3
        ldx #<c_read                    ; 2: empty (the "!" comes after 1 s)
        ldy #>c_read
        jsr cmd
        ldx #<c_read                    ; 3: empty again
        ldy #>c_read
        jsr cmd
        ldx #<c_ident                   ; 4: does anything else still work?
        ldy #>c_ident
        jsr cmd
        lda #90                         ; 1.5 s
        jsr frames
        ldx #<c_read                    ; 5: the "!"
        ldy #>c_read
        jsr cmd
        ldx #<c_write                   ; 6: "AB" out
        ldy #>c_write
        jsr cmd
        lda #10
        jsr frames
        ldx #<c_read                    ; 7: "AB" back
        ldy #>c_read
        jsr cmd
        ldx #<c_close                   ; 8
        ldy #>c_close
        jsr cmd

done:   sec
        lda tp
        sbc #<TRACE
        sta RES + 2
        lda tp + 1
        sbc #>TRACE
        sta RES + 3
        lda #$AA
        sta RES + 1
        cli
:       jmp :-

; --- one command: Y:X = length, bytes -----------------------------------------
cmd:    stx ptr
        sty ptr + 1
        lda n                           ; its record: RECS + n * $40
        lsr
        lsr
        clc
        adc #>RECS
        sta rp + 1
        lda n
        and #3
        lsr
        ror
        ror
        sta rp
        lda n
        ora #$80
        jsr ev_ctrl
        lda #1
        jsr ev_ctrl
        ldy #0
        lda (ptr),y
        sta cnt
:       iny
        lda (ptr),y
        sta UCI_CMD
        cpy cnt
        bne :-
        lda #2
        jsr ev_ctrl
        lda #CT_PUSH
        sta UCI_CTRL
        lda #3
        jsr ev_ctrl
@wait:  lda UCI_CTRL
        cmp last
        beq :+
        sta last
        lda #4
        jsr ev
        lda last
:       tax
        and #ST_STATE
        cmp #$10
        beq @wait
        txa
        and #ST_BUSY
        bne @wait
        txa
        and #ST_ERR
        beq @data
        lda #5
        jsr ev_ctrl
        lda #CT_CLRERR
        sta UCI_CTRL
        lda #6
        jsr ev_ctrl
@data:  ldy #1
:       lda UCI_CTRL
        and #ST_DATA_AV
        beq @stat
        lda UCI_RESP
        cpy #$20
        bcs :-
        sta (rp),y
        iny
        bne :-
@stat:  dey
        tya
        ldy #0
        sta (rp),y
        lda #7
        jsr ev_ctrl
        ldy #$20
:       lda UCI_CTRL
        and #ST_STAT_AV
        beq @send
        lda UCI_STAT
        cpy #$3F
        bcs :-
        sta (rp),y
        iny
        bne :-
@send:  lda #8
        jsr ev_ctrl
        lda UCI_CTRL
        and #ST_STATE
        beq @out
        lda #CT_DACC
        sta UCI_CTRL
        lda #9
        jsr ev_ctrl
:       lda UCI_CTRL
        and #ST_DACC
        bne :-
        lda #10
        jsr ev_ctrl
@out:   inc n
        rts

; the event in A and the control register now
ev_ctrl:
        pha
        lda UCI_CTRL
        sta last
        pla
ev:     ldy #0
        sta (tp),y
        iny
        lda last
        sta (tp),y
        clc
        lda tp
        adc #2
        sta tp
        bcc :+
        inc tp + 1
:       lda tp + 1                      ; stop short of the records
        cmp #>RECS
        bcc :+
        dec tp + 1
:       rts

; A frames, by the raster
frames: tax
@f:     lda $D012
        cmp #$F8
        bne @f
:       lda $D012
        cmp #$F8
        beq :-
        dex
        bne @f
        rts

c_ident:  .byte 2, NET, $01
c_tcp:    .byte tcp_end - c_tcp - 1, NET, $07, <TCP_PORT, >TCP_PORT
          .byte NET_HOST, 0
tcp_end:
c_read:   .byte 5, NET, $10, 0, 16, 0
c_write:  .byte 5, NET, $11, 0, "AB"
c_close:  .byte 3, NET, $09, 0
