; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; arena64.s - the arena on a stock C64: the game of arena_core.inc (the same
; as the VIC-X build's, so the two can play each other through the relay and
; agree on every checksum) shown with the VIC-II alone. notes/arena.md.
;
; Display, all in VIC bank 2 ($8000-$BFFF):
;   $8000  the score line's screen (rows 0-1), in the character ROM's font
;          (the VIC-II sees the ROM at $9000; the CPU sees RAM there, which
;          holds the solid map)
;   $8400, $8800  two playfield screens, rows 2-24, double-buffered
;   $A000  the arena's multicolour characters (2x2 a 16-pixel map cell),
;          240-255 the bullets (2x2 pixels, at 4 x 4 places in a character)
;   $A800  sprites: 16 ship headings (multicolour), 4 explosion frames,
;          8 opponent arrows (sprites 4-7, hi-res)
; A raster interrupt at line 65 switches to the playfield late in line 66
; (its fine scroll, 38 columns, multicolour, the shown buffer); the first
; character row after that starts 0-7 lines below line 67, which is the
; vertical fine scroll (the lines between show the idle byte at $BFFF,
; black). At line 251 it switches back to the score line and flags a frame.
;
; Each frame: the step (every second frame, or as the relay or replay say),
; the camera, the four ships' sprites, then the playfield: bullets off the
; shown screen; if the camera moved to another character, the shown screen
; is copied into the other one shifted by a character and the new edge
; drawn (or, after a jump, the whole of it); then the bullets drawn as
; characters into the screen to be shown. The interrupt shows it from the
; next frame's line 66 on.
;
; Joystick in port 2: left and right turn, up thrusts, down brakes, fire
; shoots. Builds as arena.s does: NET, REPLAY, AUTOPLAY, SEED=n.

.include "arena64.inc"                  ; generated: relay, colours

HUD_SCR    = $8000
SCR_A      = $8400
SCR_B      = $8800
CHARS      = $A000
SPRITES    = $A800
SOLID_RAM  = $9000
SPR_PTR    = (SPRITES - $8000) / 64     ; heading 0's sprite
SPR_BOOM   = SPR_PTR + 16
SPR_ARROW  = SPR_PTR + 20               ; 8 directions
PF_ROWS    = 23                         ; screen rows 2-24
PF_OFF     = 80                         ; row 2 in a screen
CAM_DX     = 160                        ; the camera keeps its ship at (160, 92)
CAM_DY     = 92
PF_LINE    = 67                         ; the playfield's line 0 (fine scroll 0)
D016_HUD   = $08                        ; 40 columns, hi-res
D018_HUD   = $04                        ; screen $8000, the ROM's characters
D018_A     = $18                        ; screen $8400, characters $A000
D018_B     = $28                        ; screen $8800
COL_HI     = 6                          ; blue: the menu's highlight
NO_COARSE  = $FF                        ; no screen drawn yet

.if .defined(REPLAY)
REPLAY_RAM = replay_data
.macro REPLAY_LOAD
.endmacro
.endif
.include "arena_core.inc"

.macro COPY from, to, len
        lda #<from
        sta src
        lda #>from
        sta src + 1
        lda #<to
        sta dst
        lda #>to
        sta dst + 1
        ldx #>(len)
        lda #<(len)
        jsr copy
.endmacro

; zero page of the display's own (the core uses $10-$1F)
src        = $F7                        ; 2
dst        = $F9                        ; 2
mp         = $FB                        ; 2: a map row
scr        = $FD                        ; 2: a screen row

.segment "LOADADDR"
        .word $0801
.segment "EXEHDR"
        .word @next
        .word 10                        ; 10 SYS 2061
        .byte $9E, "2061", 0
@next:  .word 0
        jmp start                       ; $080D: past the core's code

.code
start:  sei
        cld
        ldx #$FF
        txs
        lda #$7F                        ; CIA interrupts off: the raster drives it
        sta $DC0D
        sta $DD0D
        lda $DC0D
        lda $DD0D
        lda #$36                        ; the KERNAL in (its interrupt entry), BASIC out
        sta $01
        lda #$0B                        ; screen off while setting up
        sta $D011
        lda #0
        sta $D015
        sta $D020
        sta $D021
        sta $D01B                       ; sprites in front
        sta $D017
        sta $D01D

        ; the data into the VIC bank and the solid map under the ROM's image
        COPY chars_bin, CHARS, 2048
        COPY sprites_bin, SPRITES, 28 * 64
        COPY solid_bin, SOLID_RAM, 4096
        lda #0
        sta $BFFF                       ; the idle byte: black between score line and playfield
        ldx #0                          ; screens: spaces / character 0
:       lda #$20
        sta HUD_SCR,x
        sta HUD_SCR + $100,x
        sta HUD_SCR + $200,x
        sta HUD_SCR + $2E8,x
        lda #0
        sta SCR_A,x
        sta SCR_A + $100,x
        sta SCR_A + $200,x
        sta SCR_A + $2E8,x
        sta SCR_B,x
        sta SCR_B + $100,x
        sta SCR_B + $200,x
        sta SCR_B + $2E8,x
        lda #8 | COL_CRAM               ; colour RAM: multicolour, colour 3
        sta $D800,x
        sta $D900,x
        sta $DA00,x
        sta $DAE8,x
        inx
        bne :-
        ldx #79                         ; rows 0-1: the score line's (white until hud)
        lda #1
:       sta $D800,x
        dex
        bpl :-
        lda #COL_D022
        sta $D022
        lda #COL_D023
        sta $D023
        lda #COL_HI                     ; the menu's highlight (ECM background 3)
        sta $D024
        lda #COL_SPR1
        sta $D025
        lda #COL_SPR2
        sta $D026
        lda $DD02                       ; VIC bank 2: $8000
        ora #3
        sta $DD02
        lda $DD00
        and #$FC
        ora #1
        sta $DD00
        lda #D018_HUD
        sta $D018
        lda #D016_HUD
        sta $D016

        ldx #me - p_xl                  ; the display's shared variables
        lda #0
:       sta p_xl,x
        dex
        bpl :-
        ldx #disp_end - disp_start - 1  ; and its own
:       sta disp_start,x
        dex
        bpl :-
        lda #NO_COARSE
        sta cxw
        lda #D018_A
        sta pf_d018
        lda #$18 | 3
        sta pf_d011
        lda #$10
        sta pf_d016

.if .defined(MENU)
        jsr menu_start                  ; ARENA.CFG, the menu over a game of bots
.elseif .defined(NET)
        jsr game_clear
        jsr net_init
.elseif .defined(REPLAY)
        jsr replay_init
.else
        jsr game_clear
.ifdef SEED
        lda #<SEED
        sta rng
        lda #>SEED
        sta rng + 1
.else
        lda $D012                       ; a different game each time
        eor #$5A
        sta rng
        lda $DC04
        ora #1
        sta rng + 1
.endif
.ifdef AUTOPLAY
        lda #%1111
.else
        lda #%1110
.endif
        sta bots
        lda #%1111
        sta present
        jsr new_round
        jsr hud
.endif
        jsr sfx_init                    ; the SID (arena_sfx.inc)
        jsr show                        ; the first screen

        lda #<irq                       ; the raster interrupt, through the KERNAL's vector
        sta $0314
        lda #>irq
        sta $0315
        lda #$1B
        sta $D011
        lda #65
        sta $D012
        lda #1
        sta $D01A
        lda $D019
        sta $D019
        cli

; --- the frame loop ------------------------------------------------------------
loop:   lda newframe                    ; line 251
        beq loop
        lda #0
        sta newframe
        inc frame
        sta half
.if .defined(MENU)
        jsr frame_logic
.elseif .defined(NET)
        jsr net_frame
.elseif .defined(REPLAY)
        jsr replay_frame
.else
        lda frame
        and #1
        bne :+
        lda $DC00                       ; port 2, active low
        eor #$FF
        and #$1F
        sta in
        jsr game_step                   ; a step every second frame
        jsr hud
:
.endif
        jsr sfx_frame
        jsr show
        jsr fps_tick
        jmp loop

; --- the raster interrupt ------------------------------------------------------
irq:    lda $D019
        sta $D019
        lda irq_n
        bne :+
        jmp @pf
:       cmp #3
        bne :+
        jmp @bottom
:       cmp #1
        beq @btop
:       lda $D012                       ; 2: the band's last line, late: the playfield again
        cmp band_w
        bcc :-
        ldx #7
:       dex
        bne :-
        lda pf_d011
        sta $D011
        lda pf_d016
        sta $D016
        lda pf_d018
        sta $D018
        lda spr_on
        sta $D015
        lda #251
        sta $D012
        lda #3
        sta irq_n
        jmp $EA81
@btop:                                  ; 1: the line before text row 3, late:
:       lda $D012                       ; the menu's band (rows 3-21 of the score
        cmp band_w                      ; line's screen, extended background
        bcc :-                          ; colours, no sprites)
        ldx #7
:       dex
        bne :-
        lda #D018_HUD
        sta $D018
        lda #D016_HUD
        sta $D016
        lda pf_d011
        ora #$40
        sta $D011
        lda #0
        sta $D015
        lda pf_d011                     ; its end: the last line of row 21
        and #7
        clc
        adc #222
        sta $D012
        adc #1
        sta band_w
        lda #2
        sta irq_n
        jmp $EA81
@pf:
:       lda $D012                       ; line 66, late: the playfield from here
        cmp #66
        bcc :-
        ldx #7
:       dex
        bne :-
        lda pf_d011
        sta $D011
        lda pf_d016
        sta $D016
        lda pf_d018
        sta $D018
        lda band                        ; the menu's band: rows 3-21 at the same
        beq :+                          ; fine scroll (pan_cam keeps it still)
        lda pf_d011
        and #7
        clc
        adc #70
        sta $D012
        adc #1
        sta band_w
        lda #1
        sta irq_n
        jmp $EA81
:       lda #251
        sta $D012
        lda #3
        sta irq_n
        jmp $EA81
@bottom:
        lda #$1B                        ; the score line again
        sta $D011
        lda #D016_HUD
        sta $D016
        lda #D018_HUD
        sta $D018
        inc newframe
        inc irq_frames
        lda #65
        sta $D012
        lda #0
        sta irq_n
        jmp $EA81

; ===========================================================================
; show: camera, sprites, playfield and bullets for the next frame
; ===========================================================================
show:
.if .defined(MENU)
        lda mode                        ; the menu: the camera drifts (pan_cam)
        bne :+
        jsr pan_cam
        jmp @cam
:
.endif
        ldx me                          ; the camera: this machine's ship at (CAM_DX, CAM_DY)
        jsr ship_px
        sec
        lda tx
        sbc #<CAM_DX
        sta cam_x
        lda tx + 1
        sbc #>CAM_DX
        and #3
        sta cam_x + 1
        sec
        lda ty
        sbc #<CAM_DY
        sta cam_y
        lda ty + 1
        sbc #>CAM_DY
        and #3
        sta cam_y + 1
@cam:   jsr ships
        jsr bullets_off
        jsr scroll
        jsr bullets_on
        sei                             ; the interrupt takes the three together
        lda new_d011
        sta pf_d011
        lda new_d016
        sta pf_d016
        lda new_d018
        sta pf_d018
        cli
        rts

.if .defined(MENU)
; panel_on, panel_off: the menu's band (the interrupt draws it)
panel_on:
        lda #1
        sta band
        rts
panel_off:
        lda #0
        sta band
        rts

; disk_quiet, disk_resume: no raster interrupt while the KERNAL uses the
; disk; the whole picture is then the band's (the score line's screen,
; extended background colours, no sprites), set below the picture
disk_quiet:
        lda #0
        sta $D01A
:       bit $D011                       ; line 256 or later
        bpl :-
        lda #D018_HUD
        sta $D018
        lda #D016_HUD
        sta $D016
        lda pf_d011
        ora #$40
        sta $D011
        lda #0
        sta $D015
        rts
disk_resume:
        lda $D019
        sta $D019
        lda #1
        sta $D01A
        rts
.endif

; --- the ships: sprites 0-3 --------------------------------------------------
ships:  lda #0
        sta spr_on
        sta spr_msb
        sta spr_mc
        ldx #PLAYERS - 1
@s:     stx cur
        lda present
        and bit_of,x
        bne :+
        jmp @next
:       lda s_dead,x
        beq @alive
        lda #DEAD_STEPS                 ; exploding: frames 0-3 over the first 32 steps
        sec
        sbc s_dead,x
        cmp #32
        bcs @next
        lsr
        lsr
        lsr
        clc
        adc #SPR_BOOM
        sta t3
        lda #7                          ; yellow, hi-res
        sta $D027,x
        lda s_xl,x
        sta tx
        lda s_xh,x
        sta tx + 1
        lda s_yl,x
        sta ty
        lda s_yh,x
        sta ty + 1
        jsr to_px
        jmp @place
@alive: lda s_inv,x                     ; invulnerable: blink
        and #2
        bne @next
        jsr ship_px
        ldx cur
        lda s_head,x
        clc
        adc #SPR_PTR
        sta t3
        lda pl_col,x
        sta $D027,x
        lda spr_mc
        ora bit_of,x
        sta spr_mc
@place: ldx cur
        jsr spr_xy
        bcs @hide
        lda t3                          ; the pointer, in every screen the VIC-II may show
        sta HUD_SCR + $3F8,x
        sta SCR_A + $3F8,x
        sta SCR_B + $3F8,x
        lda spr_on
        ora bit_of,x
        sta spr_on
        jmp @next
@hide:  lda spr_mc                      ; (an exploding ship has no multicolour bit set)
        and nbit_of,x
        sta spr_mc
@next:  ldx cur
        dex
        bmi :+
        jmp @s
:       jsr arrows                      ; sprites 4-7: the opponent arrows
        ldx #PLAYERS - 1
@a:     lda arr_d,x
        bmi @anext
        clc
        adc #SPR_ARROW
        sta HUD_SCR + $3F8 + 4,x
        sta SCR_A + $3F8 + 4,x
        sta SCR_B + $3F8 + 4,x
        lda pl_col,x
        sta $D027 + 4,x
        txa
        asl
        tay
        clc                             ; X: 24 + x - 12
        lda arr_xl,x
        adc #12
        sta $D008,y
        lda arr_xh,x
        adc #0
        beq :+
        lda spr_msb
        ora bit4_of,x
        sta spr_msb
:       clc                             ; Y: as spr_xy's
        lda arr_y,x
        adc #PF_LINE - 10
        sta $D009,y
        lda spr_on
        ora bit4_of,x
        sta spr_on
@anext: dex
        bpl @a
        lda spr_mc
        sta $D01C
        lda spr_msb
        sta $D010
        lda spr_on
        sta $D015
        rts

; spr_xy: X = sprite, tx, ty = world pixels of its centre -> its registers;
; carry set when it is off the playfield
spr_xy: txa
        asl
        tay
        sec                             ; dx = tx - cam_x, 10 bits
        lda tx
        sbc cam_x
        sta t0
        lda tx + 1
        sbc cam_x + 1
        and #3
        sta t1
        clc                             ; + 12: the sprite's left edge at 24 + dx - 12
        lda t0
        adc #12
        sta t0
        lda t1
        adc #0
        and #3
        sta t1
        cmp #2                          ; under 344 (or wrapped to the left border): on
        bcs @off
        cmp #1
        bne :+
        lda t0
        cmp #344 - 256
        bcs @off
        lda spr_msb
        ora bit_of,x
        sta spr_msb
:       lda t0
        sta $D000,y
        sec                             ; dy = ty - cam_y, 10 bits
        lda ty
        sbc cam_y
        sta t0
        lda ty + 1
        sbc cam_y + 1
        and #3
        bne @off                        ; 256 or more (or above): off
        lda t0
        cmp #10                         ; its top would reach the score line
        bcc @off
        cmp #PF_ROWS * 8 + 10
        bcs @off
        adc #PF_LINE - 10               ; (carry clear)
        sta $D001,y
        clc
        rts
@off:   sec
        rts

; --- the playfield -------------------------------------------------------------
; scroll: the camera -> the character at the screen's top left (ncx, ncy),
; the fine scroll, and the screen to show; draws that screen when the
; character changed
scroll: lda cam_x                       ; ncx = (cam_x + 7) / 8, 0-127
        clc
        adc #7
        sta t0
        lda cam_x + 1
        adc #0
        lsr
        ror t0
        lsr
        ror t0
        lsr
        ror t0
        lda t0
        and #127
        sta ncx
        lda cam_y
        clc
        adc #7
        sta t0
        lda cam_y + 1
        adc #0
        lsr
        ror t0
        lsr
        ror t0
        lsr
        ror t0
        lda t0
        and #127
        sta ncy
        lda cam_x                       ; x fine: (-cam_x) & 7
        eor #$FF
        clc
        adc #1
        and #7
        ora #$10                        ; multicolour, 38 columns
        sta new_d016
        lda cam_y                       ; y fine u = (-cam_y) & 7; yscroll (u + 3) & 7
        eor #$FF
        clc
        adc #4
        and #7
        ora #$18                        ; screen on, 25 rows
        sta new_d011

        lda shown                       ; the screen shown now and the other one
        jsr screen_of
        lda ncx
        cmp cxw
        bne @move
        lda ncy
        cmp cyw
        bne @move
        lda shown                       ; the same character: draw into the shown screen
        sta target
        jmp @d018
@move:  lda cxw
        cmp #NO_COARSE
        beq @full
        sec                             ; dx, dy: -1, 0 or 1 (mod 128), else a jump
        lda ncx
        sbc cxw
        and #127
        sta sdx
        cmp #2
        bcc :+
        cmp #127
        bne @full
:       sec
        lda ncy
        sbc cyw
        and #127
        sta sdy
        cmp #2
        bcc :+
        cmp #127
        bne @full
:       jsr shift_copy
        jmp @flip
@full:  lda shown
        eor #1
        jsr screen_of_dst
        ldx #PF_ROWS - 1
:       stx t2
        jsr draw_row
        ldx t2
        dex
        bpl :-
@flip:  lda ncx
        sta cxw
        lda ncy
        sta cyw
        lda shown
        eor #1
        sta shown
        sta target
@d018:  ldx target
        lda d018_of,x
        sta new_d018
        rts

; screen_of: A = 0/1 -> src = that screen's row 2; screen_of_dst: -> dst.
; Both use X.
screen_of:
        tax
        lda #<PF_OFF
        sta src
        lda scr_hi,x
        sta src + 1
        rts
screen_of_dst:
        tax
        lda #<PF_OFF
        sta dst
        lda scr_hi,x
        sta dst + 1
        rts

; shift_copy: the shown screen (src) into the other one shifted by (sdx,
; sdy) characters, then the new edge row and column drawn. One linear copy:
; other[i] = shown[i + 40 sdy + sdx] for the 920 characters; what wraps
; at the row ends lands in the edge column, drawn after.
shift_copy:
        lda shown
        eor #1
        jsr screen_of_dst
        lda sdy                         ; offset = 40 * dy + dx, dy and dx -1..1
        ldx #0
        cmp #1
        bne :+
        ldx #40
:       cmp #127
        bne :+
        ldx #<-40
:       stx t0
        lda #0
        cpx #$80
        bcc :+
        lda #$FF
:       sta t1
        lda sdx
        ldx #0
        cmp #1
        bne :+
        ldx #1
:       cmp #127
        bne :+
        ldx #$FF
:       txa                             ; t1:t0 += dx (sign-extended)
        clc
        adc t0
        sta t0
        txa
        and #$80
        beq :+
        lda #$FF
:       adc t1
        sta t1
        clc                             ; src += offset
        lda src
        adc t0
        sta src
        lda src + 1
        adc t1
        sta src + 1
        lda src                         ; the copy's addresses into its code
        sta @s0 + 1
        sta @s1 + 1
        sta @s2 + 1
        sta @s3 + 1
        lda dst
        sta @d0 + 1
        sta @d1 + 1
        sta @d2 + 1
        sta @d3 + 1
        lda src + 1
        sta @s0 + 2
        clc
        adc #1
        sta @s1 + 2
        adc #1
        sta @s2 + 2
        adc #1
        sta @s3 + 2
        lda dst + 1
        sta @d0 + 2
        clc
        adc #1
        sta @d1 + 2
        adc #1
        sta @d2 + 2
        adc #1
        sta @d3 + 2
        ldx #0
@s0:    lda $FFFF,x                     ; 768 bytes
@d0:    sta $FFFF,x
@s1:    lda $FFFF,x
@d1:    sta $FFFF,x
@s2:    lda $FFFF,x
@d2:    sta $FFFF,x
        inx
        bne @s0
        ldx #PF_ROWS * 40 - 768 - 1     ; and the last 152
@s3:    lda $FFFF,x
@d3:    sta $FFFF,x
        dex
        cpx #$FF
        bne @s3

        lda ncx                         ; the new coarse position for the edges
        sta cxw
        lda ncy
        sta cyw
        lda sdy                         ; a new row: the bottom one or the top one
        beq @col
        ldx #PF_ROWS - 1
        cmp #1
        beq :+
        ldx #0
:       stx t2
        jsr draw_row
@col:   lda sdx                         ; a new column: the right one or the left one
        beq @done
        ldx #39
        cmp #1
        beq :+
        ldx #0
:       stx t2
        jsr draw_col
@done:  rts

; draw_row: screen row t2 (0-22) of the screen at dst, from the map at
; (cxw, cyw); keeps t2
draw_row:
        ldx t2
        clc                             ; scr = dst + 40 row
        lda dst
        adc mul40_lo,x
        sta scr
        lda dst + 1
        adc mul40_hi,x
        sta scr + 1
        txa                             ; the world row: (cyw + row) & 127
        clc
        adc cyw
        and #127
        jsr row_setup
        lda cxw
        sta t0                          ; the world column
        ldy #0
dr_c:   lda t0
        lsr                             ; carry: the right half of a cell
        sty t1
        tay
        lda (mp),y                      ; the cell's type
        tax
        bcs dr_r
dr_l:   lda cells_tl,x                  ; (row_setup points these at the top or bottom pair)
        jmp dr_put
dr_r:   lda cells_tr,x
dr_put: ldy t1
        sta (scr),y
        lda t0
        clc
        adc #1
        and #127
        sta t0
        iny
        cpy #40
        bne dr_c
        rts

; draw_col: screen column t2 (0-39), all 23 rows, of the screen at dst
draw_col:
        lda #0
        sta t3                          ; the row
@r:     ldx t3
        clc
        lda dst
        adc mul40_lo,x
        sta scr
        lda dst + 1
        adc mul40_hi,x
        sta scr + 1
        txa
        clc
        adc cyw
        and #127
        jsr row_setup
        lda t2
        clc
        adc cxw
        and #127
        lsr
        tay
        lda (mp),y
        tax
        bcs :+
        lda dr_l + 1            ; the same tables as draw_row
        sta @lt + 1
        lda dr_l + 2
        sta @lt + 2
@lt:    lda cells_tl,x
        jmp @put
:       lda dr_r + 1
        sta @rt + 1
        lda dr_r + 2
        sta @rt + 2
@rt:    lda cells_tr,x
@put:   ldy t2
        sta (scr),y
        inc t3
        lda t3
        cmp #PF_ROWS
        bne @r
        rts

; row_setup: A = world character row (0-127) -> mp = its map row, and
; draw_row's two table reads at the top or the bottom pair
row_setup:
        pha
        lsr                             ; the cell row: 64 bytes each
        sta mp + 1
        lda #0
        lsr mp + 1
        ror
        lsr mp + 1
        ror
        clc
        adc #<map_bin
        sta mp
        lda mp + 1
        adc #>map_bin
        sta mp + 1
        pla
        and #1
        beq :+
        lda #>cells_bl
        sta dr_l + 2
        lda #>cells_br
        sta dr_r + 2
        rts
:       lda #>cells_tl
        sta dr_l + 2
        lda #>cells_tr
        sta dr_r + 2
        rts

; --- the bullets: characters, 2x2 pixels at 4 x 4 places in one ---------------
; bullets_off: the characters under last frame's bullets back, newest first
bullets_off:
        lda shown                       ; (screen_of uses X)
        jsr screen_of
        ldx nbul
        beq @done
@b:     dex
        clc
        lda src
        adc bul_lo,x
        sta scr
        lda src + 1
        adc bul_hi,x
        sta scr + 1
        ldy #0
        lda bul_old,x
        sta (scr),y
        txa
        bne @b
        stx nbul
@done:  rts

; bullets_on: every bullet in flight into the target screen, half a step
; back when `half' (as the VIC-X display does)
bullets_on:
        lda target
        jsr screen_of
        lda #0
        sta nbul
        ldx #NB - 1
@b:     lda b_life,x
        bne :+
        jmp @next
:       stx cur
        lda b_xl,x
        sta tx
        lda b_xh,x
        sta tx + 1
        lda b_yl,x
        sta ty
        lda b_yh,x
        sta ty + 1
        lda half
        beq @px
        lda b_vxh,x                     ; minus half the velocity
        cmp #$80
        ror
        sta t1
        lda b_vxl,x
        ror
        sta t0
        sec
        lda tx
        sbc t0
        sta tx
        lda tx + 1
        sbc t1
        sta tx + 1
        lda b_vyh,x
        cmp #$80
        ror
        sta t1
        lda b_vyl,x
        ror
        sta t0
        sec
        lda ty
        sbc t0
        sta ty
        lda ty + 1
        sbc t1
        sta ty + 1
@px:    jsr to_px                       ; world pixels, 10 bits
        lda tx                          ; screen column = (tx / 8 - cxw) & 127
        sta t0
        lda tx + 1
        lsr
        ror t0
        lsr
        ror t0
        lsr
        ror t0
        lda t0
        sec
        sbc cxw
        and #127
        cmp #40
        bcs @skip
        sta t2
        lda ty
        sta t0
        lda ty + 1
        lsr
        ror t0
        lsr
        ror t0
        lsr
        ror t0
        lda t0
        sec
        sbc cyw
        and #127
        cmp #PF_ROWS
        bcs @skip
        tay                             ; the place: 40 row + column
        ldx nbul
        clc
        lda mul40_lo,y
        adc t2
        sta bul_lo,x
        lda mul40_hi,y
        adc #0
        sta bul_hi,x
        clc
        lda src
        adc bul_lo,x
        sta scr
        lda src + 1
        adc bul_hi,x
        sta scr + 1
        ldy #0
        lda (scr),y
        sta bul_old,x
        lda ty                          ; the character: 4 (y & 7) / 2 + (x & 7) / 2
        and #6
        asl
        sta t0
        lda tx
        and #6
        lsr
        ora t0
        clc
        adc #BULLET_CH
        sta (scr),y
        inc nbul
@skip:  ldx cur
@next:  dex
        bmi :+
        jmp @b
:       rts

; --- the frame rate: main loop passes a second, "FPS nn" on row 1 -------------
fps_tick:
        inc fps_loops
        lda $02A6                       ; 50 interrupts a second on PAL, 60 on NTSC
        tax
        lda hz_of,x
        cmp irq_frames
        beq :+
        bcs @done
:       sei
        lda irq_frames
        sec
        sbc hz_of,x
        sta irq_frames
        cli
        ldx #3
:       lda fps_label,x
        sta HUD_SCR + 40 + 32,x
        dex
        bpl :-
        lda fps_loops
        jsr dec2
        sta HUD_SCR + 40 + 36
        lda t0
        sta HUD_SCR + 40 + 37
        lda #0
        sta fps_loops
@done:  rts


; copy: X pages and A bytes from src to dst
copy:   sta t0
        ldy #0
        cpx #0
        beq @rest
@p:     lda (src),y
        sta (dst),y
        iny
        bne @p
        inc src + 1
        inc dst + 1
        dex
        bne @p
@rest:  ldy t0
        beq @done
        dey
:       lda (src),y
        sta (dst),y
        dey
        cpy #$FF
        bne :-
@done:  rts

.rodata
scr_hi:     .byte >SCR_A, >SCR_B
d018_of:    .byte D018_A, D018_B
nbit_of:    .byte $FE, $FD, $FB, $F7
bit4_of:    .byte $10, $20, $40, $80
hz_of:      .byte 60, 50                ; $02A6: 0 NTSC, 1 PAL
fps_label:  .byte $06, $10, $13, $20    ; "FPS "
mul40_lo:
.repeat PF_ROWS, i
            .byte <(i * 40)
.endrepeat
mul40_hi:
.repeat PF_ROWS, i
            .byte >(i * 40)
.endrepeat
chars_bin:  .incbin "chars.bin"
sprites_bin: .incbin "sprites.bin"
solid_bin:  .incbin "solid.bin"
map_bin:    .incbin "map.bin"
.if .defined(REPLAY)
replay_data: .incbin "replay.bin"
.endif

.segment "ALIGNED"
cells_tl:   .incbin "cells.bin", 0, 256
cells_tr:   .incbin "cells.bin", 256, 256
cells_bl:   .incbin "cells.bin", 512, 256
cells_br:   .incbin "cells.bin", 768, 256

.bss
disp_start:
shown:      .res 1                      ; the screen shown (0: A, 1: B)
target:     .res 1                      ; the screen this frame's bullets go into
cxw:        .res 1                      ; the shown screen's top-left character
cyw:        .res 1
ncx:        .res 1
ncy:        .res 1
sdx:        .res 1
sdy:        .res 1
pf_d011:    .res 1                      ; the playfield's registers, read by the interrupt
pf_d016:    .res 1
pf_d018:    .res 1
new_d011:   .res 1
new_d016:   .res 1
new_d018:   .res 1
band:       .res 1                      ; MENU: the panel's band shows
band_w:     .res 1                      ; the line the interrupt waits for
spr_on:     .res 1
spr_msb:    .res 1
spr_mc:     .res 1
nbul:       .res 1
bul_lo:     .res NB
bul_hi:     .res NB
bul_old:    .res NB
irq_n:      .res 1
newframe:   .res 1
frame:      .res 1
irq_frames: .res 1
fps_loops:  .res 1
disp_end:
