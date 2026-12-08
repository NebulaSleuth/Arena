; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; arena_boot.s - ARENA, the launcher on the arena's disk: runs ARENA-X (the
; VIC-X version, which loads its data from ARENA.DAT) when the machine has
; VIC-X, else ARENA-64 (the stock C64 version), from the drive it was
; loaded from. Built by arena64_build.py --disk.
;
; VIC-X answers "VX" at $D040-$D041 once unlocked. On a stock VIC-II those
; addresses mirror sprite 0's X and Y, so they are set to 0 first and a
; stock machine never reads "VX" by chance.

.include "vicx.inc"

SETNAM  = $FFBD
SETLFS  = $FFBA
LOAD    = $FFD5
CHROUT  = $FFD2
DEVICE  = $BA
STUB    = $0340                         ; the cassette buffer: the loader runs here,
NAMELEN = $03A0                         ; as the program it loads replaces this one
NAMEBUF = $03A1

.segment "LOADADDR"
        .word $0801
.segment "EXEHDR"
        .word @next
        .word 10                        ; 10 SYS 2061
        .byte $9E, "2061", 0
@next:  .word 0

.code
        lda #0
        sta $D000
        sta $D001
        sei
        VICX_UNLOCK_SEQ
        lda VICX_ID0
        ldx VICX_ID1
        cli
        cmp #$56
        bne @stock
        cpx #$58
        bne @stock
        ldx #name_x - names             ; "ARENA-X"
        lda #name_x_end - name_x
        bne @go
@stock: ldx #name_64 - names            ; "ARENA-64"
        lda #name_64_end - name_64
@go:    sta NAMELEN
        ldy #0
:       lda names,x
        sta NAMEBUF,y
        jsr CHROUT                      ; (the name on the screen as it loads)
        inx
        iny
        cpy NAMELEN
        bne :-
        ldx #stub_end - stub - 1        ; the loader into the cassette buffer
:       lda stub,x
        sta STUB,x
        dex
        bpl :-
        jmp STUB

; --- the loader, run at STUB: LOAD"name",dev,1 then RUN (relocatable) -----------
stub:   lda NAMELEN
        ldx #<NAMEBUF
        ldy #>NAMEBUF
        jsr SETNAM
        lda #1                          ; file 1, the last device (8 if none), secondary 1:
        ldx DEVICE                      ; to the program's own address
        bne :+
        ldx #8
:       ldy #1
        jsr SETLFS
        lda #0
        jsr LOAD
        bcs @fail
        stx $2D                         ; the program's end: BASIC's variables start here
        sty $2E
        jsr $A659                       ; CLR, the text pointer to the program's start
        jmp $A7AE                       ; RUN
@fail:  jmp $E386                       ; BASIC's READY
stub_end:
.assert stub_end - stub <= NAMELEN - STUB, error, "the loader overruns its name"

.rodata
names:
name_x:  .byte "ARENA-X"
name_x_end:
name_64: .byte "ARENA-64"
name_64_end:
