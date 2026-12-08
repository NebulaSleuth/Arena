; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; net_probe.s - the Ultimate Command Interface's network target (3) on real
; hardware: sockets, timing and round trips, for the networked arena game
; (notes/arena.md, milestone M0).
;
; run_net_probe.py starts an echo server on the PC (TCP and UDP), builds
; this with the PC's address and ports in net_cfg.inc (NET_HOST, TCP_PORT,
; UDP_PORT), runs it on the Ultimate and reads the results from RES.
; The TCP server sends one byte "!" a second after a connection opens, then
; echoes everything; the UDP server echoes every datagram to its sender.
;
; Steps (numbers as stored under RES_STEP):
;   1 the ID register $DF1D ($C9)
;   2 NET IDENTIFY            3 GET_INTERFACE_COUNT     4 GET_IPADDR 0
;   5 OPEN_TCP                6 READ at once (nothing has arrived yet: does
;                               the read wait, and how long?)
;   7 READ until the "!"      8 32 round trips of 2 bytes
;   9 200 bytes out and back  10 CLOSE
;  11 OPEN_UDP               12 32 round trips of 2-byte datagrams
;  13 CLOSE                  14 OPEN_UDP_LOCAL (newer firmware only), CLOSE
; Times are CPU cycles, from CIA 2's timers chained into a 32-bit counter.
; No VIC-X needed.

UCI_CTRL   = $DF1C              ; write: control, read: status
UCI_CMD    = $DF1D              ; write: command data, read: ID ($C9)
UCI_RESP   = $DF1E              ; read: reply data
UCI_STAT   = $DF1F              ; read: status data

ST_BUSY    = $01
ST_DACC    = $02
ST_ERR     = $08
ST_STATE   = $30                ; 00 idle, 10 busy, 20 last data, 30 more data
ST_STAT_AV = $40
ST_DATA_AV = $80
CT_PUSH    = $01
CT_DACC    = $02
CT_ABORT   = $04
CT_CLRERR  = $08

NET        = $03                ; the network target
N_IDENT    = $01
N_IFCOUNT  = $02
N_IPADDR   = $05
N_TCP      = $07
N_UDP      = $08
N_CLOSE    = $09
N_UDPLOCAL = $0A
N_READ     = $10
N_WRITE    = $11

CIA2_TAL   = $DD04
CIA2_TAH   = $DD05
CIA2_TBL   = $DD06
CIA2_TBH   = $DD07
CIA2_CRA   = $DD0E
CIA2_CRB   = $DD0F

CHROUT     = $FFD2
PALNTSC    = $02A6              ; KERNAL: 1 = PAL

ptr        = $FB
rtbase     = $F7              ; round-trip results (RES_TCP or RES_UDP)
rtbase_reads = $F9            ; rtbase + RT_READS
rtbase_got = $FD              ; rtbase + RT_GOT

        .include "net_cfg.inc"  ; NET_HOST (string), TCP_PORT, UDP_PORT

ROUNDS     = 32
BULK       = 200

RES        = $C000
RES_ID     = RES + $00
RES_DONE   = RES + $01          ; $AA at the end
RES_PAL    = RES + $02
RES_TCPH   = RES + $03          ; socket handles
RES_UDPH   = RES + $04
RES_ERR    = RES + $10          ; + step: 1 if the error bit was set
RES_STEP   = RES + $100         ; + step * $40: +0 reply length (bytes kept),
                                ; +1 reply (up to 32), +$21 status, NUL-ended
RES_T      = RES + $500         ; 4-byte cycle counts:
RES_T6     = RES_T + $00        ;   step 6, the read with nothing there
RES_T7     = RES_T + $04        ;   step 7, until the "!" came
RES_N7     = RES_T + $08        ;   step 7, reads (2 bytes)
RES_T9     = RES_T + $0C        ;   step 9, 200 bytes out and back
RES_OK9    = RES_T + $10        ;   step 9: 1 when every byte came back right
RES_N9     = RES_T + $11        ;   step 9, bytes back (2)
RES_TCP    = RES + $600         ; step 8: per round, cycles in all (4 each),
RES_UDP    = RES + $800         ; step 12: the same
RT_ALL     = $000               ;   + 4 * round: cycles in all
RT_WRITE   = $080               ;   + 4 * round: cycles of the WRITE
RT_READS   = $100               ;   + round: READs (255 = 255 or more)
RT_GOT     = $120               ;   + round: 1 when the echo came back right

        .segment "LOADADDR"
        .word $0801
        .segment "EXEHDR"
        .word :+, 10
        .byte $9E, "2061", 0
:       .word 0

        .code
start:
        lda #$93
        jsr CHROUT
        ldx #0
        txa
:       sta RES,x
        sta RES + $100,x
        sta RES + $200,x
        sta RES + $300,x
        sta RES + $400,x
        sta RES + $500,x
        sta RES + $600,x
        sta RES + $700,x
        sta RES + $800,x
        sta RES + $900,x
        inx
        bne :-
        lda PALNTSC
        sta RES_PAL

        ldx #<m_title
        ldy #>m_title
        jsr puts
        lda UCI_CMD
        sta RES_ID
        jsr puthex
        jsr newline
        lda RES_ID
        cmp #$C9
        beq :+
        jmp finish
:       lda #CT_ABORT | CT_CLRERR
        sta UCI_CTRL
        jsr wait_idle

        lda #2                          ; identify, interfaces, address
        ldx #<c_ident
        ldy #>c_ident
        jsr step
        lda #3
        ldx #<c_ifcount
        ldy #>c_ifcount
        jsr step
        lda #4
        ldx #<c_ipaddr
        ldy #>c_ipaddr
        jsr step

        ; --- TCP -------------------------------------------------------------
        lda #5
        ldx #<c_tcp
        ldy #>c_tcp
        jsr step
        jsr step_ok
        bcc :+
        jmp udp
:       lda reply
        sta RES_TCPH
        sta handle

        jsr clock_start                 ; 6: read before anything has come
        lda #6
        sta stepno
        lda #16
        jsr do_read
        jsr clock_stop
        ldx #<RES_T6
        jsr save_clock
        jsr keep_step

        jsr clock_start                 ; 7: read until the "!"
        lda #0
        sta reads
        sta reads + 1
@hello: lda #7
        sta stepno
        lda #16
        jsr do_read
        inc reads
        bne :+
        inc reads + 1
:       jsr got_count
        bne @hi
        lda CIA2_TBH                    ; give up after about 4 s
        cmp #$FF
        bne @hi_to
        lda CIA2_TBL
        cmp #$FF - 60
        bcs @hello
@hi_to:
@hi:    jsr clock_stop
        ldx #<RES_T7
        jsr save_clock
        lda reads
        sta RES_N7
        lda reads + 1
        sta RES_N7 + 1
        jsr keep_step

        lda #8                          ; 8: round trips
        sta stepno
        lda #<RES_TCP
        sta rtbase
        lda #>RES_TCP
        sta rtbase + 1
        jsr rounds

        jsr bulk                        ; 9: 200 bytes

        lda #10
        jsr close_handle

        ; --- UDP -------------------------------------------------------------
udp:    lda #11
        ldx #<c_udp
        ldy #>c_udp
        jsr step
        jsr step_ok
        bcs udplocal
        lda reply
        sta RES_UDPH
        sta handle
        lda #12
        sta stepno
        lda #<RES_UDP
        sta rtbase
        lda #>RES_UDP
        sta rtbase + 1
        jsr rounds
        lda #13
        jsr close_handle

udplocal:
        lda #14
        ldx #<c_udplocal
        ldy #>c_udplocal
        jsr step
        jsr step_ok
        bcs finish
        lda reply
        sta handle
        lda #15
        jsr close_handle

finish: lda #$AA
        sta RES_DONE
        ldx #<m_done
        ldy #>m_done
        jsr puts
        rts

; --- round trips: ROUNDS x (WRITE 2 bytes, READ until 2 bytes) ---------------
; stepno, handle, rtbase set. A round gives up after about 0.5 s.
rounds:
        clc
        lda rtbase
        sta rtbase_reads
        adc #<RT_GOT
        sta rtbase_got
        lda rtbase + 1
        adc #>RT_READS
        sta rtbase_reads + 1
        sta rtbase_got + 1
        lda #0
        sta round
@next:  jsr clock_start
        lda round                       ; write: round number, then $A5
        sta wbuf
        lda #$A5
        sta wbuf + 1
        lda #2
        jsr do_write
        jsr clock_read                  ; the write's own time
        lda round
        asl a
        asl a
        clc
        adc #<RT_WRITE
        tay
        jsr save_clock_rt
        lda #0
        sta reads
        sta have
@rd:    lda #2
        sec
        sbc have
        jsr do_read
        lda reads
        cmp #255
        beq :+
        inc reads
:       jsr got_count                   ; copy what came into rbuf + have
        beq @chk
        ldy #0
@cp:    cpy count
        beq @chk
        ldx have
        lda reply + 2,y
        sta rbuf,x
        inc have
        iny
        bne @cp
@chk:   lda have
        cmp #2
        bcs @done
        lda CIA2_TBH                    ; about 0.5 s: 8 x 65536 cycles
        cmp #$FF
        bne @done
        lda CIA2_TBL
        cmp #$FF - 7
        bcs @rd
@done:  jsr clock_stop
        lda round
        asl a
        asl a
        tay                             ; RT_ALL = 0
        jsr save_clock_rt
        ldy round
        lda reads
        sta (rtbase_reads),y
        lda #0
        ldx have
        cpx #2
        bne @no
        ldx rbuf
        cpx round
        bne @no
        ldx rbuf + 1
        cpx #$A5
        bne @no
        lda #1
@no:    sta (rtbase_got),y
        lda #'.'
        jsr CHROUT
        inc round
        lda round
        cmp #ROUNDS
        beq :+
        jmp @next
:       jsr keep_step
        jmp newline

; --- bulk: BULK bytes out, read until they are all back -----------------------
bulk:   lda #9
        sta stepno
        ldx #0
:       txa
        eor #$5A
        sta wbuf,x
        inx
        cpx #BULK
        bne :-
        jsr clock_start
        lda #BULK
        jsr do_write
        lda #0
        sta have
@rd:    lda #BULK
        sec
        sbc have
        jsr do_read
        jsr got_count
        beq @chk
        ldy #0
@cp:    cpy count
        beq @chk
        ldx have
        lda reply + 2,y
        sta rbuf,x
        inc have
        iny
        bne @cp
@chk:   lda have
        cmp #BULK
        bcs @done
        lda CIA2_TBH                    ; about 2 s
        cmp #$FF
        bne @done
        lda CIA2_TBL
        cmp #$FF - 30
        bcs @rd
@done:  jsr clock_stop
        ldx #<RES_T9
        jsr save_clock
        lda have
        sta RES_N9
        ldx #0
@cmp:   cpx have
        beq @end
        txa
        eor #$5A
        cmp rbuf,x
        bne @bad
        inx
        bne @cmp
@end:   cpx #BULK
        bne @bad
        lda #1
        sta RES_OK9
@bad:   jmp keep_step

; --- commands built in cbuf ------------------------------------------------------
; do_read: READ_SOCKET handle, A bytes. Reply in reply (count, data).
do_read:
        sta cbuf + 4
        lda #0
        sta cbuf + 5
        lda #NET
        sta cbuf + 1
        lda #N_READ
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        lda #5
        sta cbuf
        jmp run_cbuf

; do_write: WRITE_SOCKET handle, A bytes from wbuf.
do_write:
        sta cnt
        lda #NET
        sta cbuf + 1
        lda #N_WRITE
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        ldx #0
:       lda wbuf,x
        sta cbuf + 4,x
        inx
        cpx cnt
        bne :-
        txa
        clc
        adc #3
        sta cbuf
        jmp run_cbuf

; close_handle: A = step number; CLOSE_SOCKET handle.
close_handle:
        pha
        lda #3
        sta cbuf
        lda #NET
        sta cbuf + 1
        lda #N_CLOSE
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        pla
        ldx #<cbuf
        ldy #>cbuf
        jmp step

run_cbuf:
        ldx #<cbuf
        ldy #>cbuf
        jmp uci_run

; got_count: Z clear when the last READ brought data; count = bytes (<= 255).
; A reply without its 2-byte header, or $FFFF (no data), counts as none.
got_count:
        lda #0
        sta count
        lda rlen
        cmp #2
        bcc @none
        lda reply + 1
        bne @none
        lda reply
        sta count
@none:  lda count
        rts

; --- one step: run the command, keep reply and status -------------------------
; A = step number, X/Y = command (length byte, then the bytes).
step:   sta stepno
        jsr uci_run
keep_step:                              ; store reply and status of the last command
        lda stepno
        jsr step_ptr
        ldy #0
        lda rlen
        cmp #32
        bcc :+
        lda #32
:       sta (ptr),y
        tax
        beq @st
:       lda reply,y
        iny
        sta (ptr),y
        dex
        bne :-
@st:    ldy #$21
        ldx #0
:       lda sbuf,x
        sta (ptr),y
        beq :+
        iny
        inx
        cpy #$3F
        bne :-
        lda #0
        sta (ptr),y
:       lda stepno                      ; on screen: "n status"
        cmp #10
        bcc :+
        lda #'1'
        jsr CHROUT
        lda stepno
        sec
        sbc #10
:       ora #$30
        jsr CHROUT
        lda #' '
        jsr CHROUT
        ldx #0
:       lda sbuf,x
        beq :+
        jsr CHROUT
        inx
        bne :-
:       jmp newline

step_ptr:                               ; ptr = RES_STEP + A * $40
        sta ptr + 1
        lda #0
        lsr ptr + 1
        ror a
        lsr ptr + 1
        ror a
        sta ptr
        lda ptr + 1
        clc
        adc #>RES_STEP
        sta ptr + 1
        rts

; step_ok: carry clear when the last status began "00".
step_ok:
        lda sbuf
        cmp #'0'
        bne :+
        lda sbuf + 1
        cmp #'0'
        bne :+
        clc
        rts
:       sec
        rts

; --- the command interface ------------------------------------------------------
; uci_run: X/Y = command (length, bytes). Waits for the reply. Reply bytes
; (all blocks, up to 255) in reply, their count in rlen; status in sbuf,
; NUL-ended.
uci_run:
        stx ptr
        sty ptr + 1
        ldy #0
        lda (ptr),y
        sta cnt
:       iny
        lda (ptr),y
        sta UCI_CMD
        cpy cnt
        bne :-
        lda #CT_PUSH
        sta UCI_CTRL
        lda #0
        sta rlen
        sta sbuf
@wait:  lda UCI_CTRL
        tax
        and #ST_STATE
        cmp #$10
        beq @wait
        txa
        and #ST_BUSY
        bne @wait
        txa
        and #ST_ERR
        beq @data
        ldx stepno
        lda #1
        sta RES_ERR,x
        lda #CT_CLRERR
        sta UCI_CTRL
@data:  lda UCI_CTRL                    ; reply bytes
        and #ST_DATA_AV
        beq @stat
        lda UCI_RESP
        ldx rlen
        cpx #255
        beq @data
        sta reply,x
        inc rlen
        bne @data
@stat:  ldx #0                          ; status
@st:    lda UCI_CTRL
        and #ST_STAT_AV
        beq @send
        lda UCI_STAT
        cpx #31
        bcs @st
        sta sbuf,x
        inx
        bne @st
@send:  lda #0
        sta sbuf,x
        lda UCI_CTRL                    ; more blocks?
        and #ST_STATE
        beq @idle
        cmp #$30
        php
        lda #CT_DACC
        sta UCI_CTRL
:       lda UCI_CTRL
        and #ST_DACC
        bne :-
        plp
        bne @idle                       ; that was the last block
@more:  lda UCI_CTRL                    ; wait for the next block
        and #ST_STATE
        cmp #$10
        beq @more
        jmp @data
@idle:  rts

wait_idle:
        lda UCI_CTRL
        and #ST_STATE
        bne wait_idle
        rts

; --- the cycle counter: CIA 2 timer A counts cycles, timer B its underflows ---
clock_start:
        lda #0
        sta CIA2_CRA
        sta CIA2_CRB
        lda #$FF
        sta CIA2_TAL
        sta CIA2_TAH
        sta CIA2_TBL
        sta CIA2_TBH
        lda #$51                        ; B: load, count A's underflows, run
        sta CIA2_CRB
        lda #$11                        ; A: load, continuous, run
        sta CIA2_CRA
        rts

clock_stop:
        lda #0
        sta CIA2_CRA
clock_read:                             ; clk = what is left (A low, A high, B low, B high)
:       lda CIA2_TBL
        sta clk + 2
        lda CIA2_TAL
        sta clk
        lda CIA2_TAH
        sta clk + 1
        lda CIA2_TBH
        sta clk + 3
        lda CIA2_TBL
        cmp clk + 2
        bne :-
        rts

save_clock:                             ; clk to RES_T page + X
        ldy #0
:       lda clk,y
        sta RES_T,x
        inx
        iny
        cpy #4
        bne :-
        rts

save_clock_rt:                          ; clk to (rtbase) + Y
        ldx #0
:       lda clk,x
        sta (rtbase),y
        iny
        inx
        cpx #4
        bne :-
        rts

; --- output ------------------------------------------------------------------
puts:   stx ptr
        sty ptr + 1
        ldy #0
:       lda (ptr),y
        beq :+
        jsr CHROUT
        iny
        bne :-
:       rts

newline:
        lda #13
        jmp CHROUT

puthex: pha
        lsr a
        lsr a
        lsr a
        lsr a
        jsr :+
        pla
        and #15
:       cmp #10
        bcc :+
        adc #6
:       adc #'0'
        jmp CHROUT

; --- data ----------------------------------------------------------------------
        .rodata
m_title:    .byte "VIC-X NET PROBE", 13, "1 ID $", 0
m_done:     .byte "DONE", 13, 0

c_ident:    .byte 2, NET, N_IDENT
c_ifcount:  .byte 2, NET, N_IFCOUNT
c_ipaddr:   .byte 3, NET, N_IPADDR, 0
c_tcp:      .byte tcp_end - c_tcp - 1, NET, N_TCP, <TCP_PORT, >TCP_PORT
            .byte NET_HOST, 0
tcp_end:
c_udp:      .byte udp_end - c_udp - 1, NET, N_UDP, <UDP_PORT, >UDP_PORT
            .byte NET_HOST, 0
udp_end:
c_udplocal: .byte ul_end - c_udplocal - 1, NET, N_UDPLOCAL, <UDP_PORT, >UDP_PORT, 0, 0
            .byte NET_HOST, 0
ul_end:

        .bss
stepno: .res 1
cnt:    .res 1
handle: .res 1
round:  .res 1
reads:  .res 2
have:   .res 1
count:  .res 1
rlen:   .res 1
clk:    .res 4
reply:  .res 256
sbuf:   .res 32
cbuf:   .res 256
wbuf:   .res 256
rbuf:   .res 256
