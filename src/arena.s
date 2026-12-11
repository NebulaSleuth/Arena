; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; arena.s - Arena: up to four ships in a 1024x1024 arena that wraps on every
; side (notes/arena.md, milestone M2: one player and three bots on one C64;
; the network comes in M3).
;
; The game runs in steps, 25 a second (every second PAL frame), and a step
; depends only on the game state and the four players' joystick bytes, so
; machines that start alike and get the same bytes stay alike (lockstep).
; Everything a step changes lies between state_start and state_end; the
; checksum (state_sum) covers that block. The display never changes it.
;
; Display: layer 1 is the starfield (4-bit 8x8 tiles, 512x512, scrolling at
; half speed), layer 0 the arena (8-bit 16x16 tiles, 64x64 cells = 1024
; pixels, the same size as the sprite coordinates' wrap, so a sprite's
; screen position is its world position minus the camera's, in 10 bits).
; Ships are 4-bit 32x32 sprites in palette banks 2-5 (one per player, the
; same pixels), five drawn headings and flips for the other eleven;
; bullets 4-bit 8x8 in bank 6, explosions in bank 7. Between two steps the
; display draws the ships halfway, so motion is smooth at 50 frames.
;
; A raster interrupt splits the screen: text rows 0-1 (the score line) show
; the VIC-II alone; below, the layers and sprites, with the VIC-II's
; background transparent. At line 251 it flags a new frame: the main loop
; starts the sprite table's DMA, sets the scroll registers, runs a step
; every second frame and builds the next frame's sprite table.
;
; Joystick in port 2: left and right turn, up thrusts, down brakes, fire
; shoots.
;
; Built with VICX_DEMO_DEFS="AUTOPLAY SEED=$1234" (build.py passes them to
; ca65 as -D), slot 0 is a bot too and the seed is fixed, and at step
; CHECK_STEP the score line shows the state checksum: the same on every
; machine (PAL, NTSC, any core) if the step depends on nothing else.

NEED_XRAM_MB = 2
NEED_FEAT    = VICX_FEAT_TILES | VICX_FEAT_SPRITES | VICX_FEAT_BLITTER
CPU_TEXT     = $0400 + 1 * 40 + 32  ; "FPS nn" on the score line's second row
LD_IN_FIT    = 1                    ; the loader's buffer sized to the data's
LD_IN        = ($6000 - DATA_MAX_PACKED - $100) & $FF00   ; largest block, under LD_OUT
.include "demo.inc"
.include "assets.inc"

; --- VRAM ----------------------------------------------------------------
BACK_TILES_V  = $00000
FRONT_TILES_V = $06000
BACK_MAP_V    = $08000
FRONT_MAP_V   = $0A000
SHIP_V        = $0C000              ; 5 frames of 512 bytes
BULLET_V      = $0CC00              ; 4 frames of 32 bytes
BOOM_V        = $0D000              ; 4 frames of 512 bytes
ARROW_V       = $0E000              ; 4 colours x 8 directions, 16x16 4-bit (palette 0-15)
.assert BACK_TILES_V + BACK_TILES_LEN <= FRONT_TILES_V, error, "back tiles overrun"
.assert FRONT_TILES_V + FRONT_TILES_LEN <= BACK_MAP_V, error, "front tiles overrun"
.assert BACK_MAP_LEN = 8192 && FRONT_MAP_LEN = 8192, error, "maps are 64x64"
.assert SHIP_V + SHIP_SPR_LEN <= BULLET_V, error, "ship frames overrun"
.assert BOOM_V + BOOM_SPR_LEN <= ARROW_V, error, "explosions overrun"

SOLID_RAM     = $C000               ; 64x64 bytes, 1 = solid (from XRAM)
.assert SOLID_LEN = 4096, error, "the solid map is 64x64"
HUD_SCR       = $0400               ; the score line: VIC-II text rows 0-1
PANEL_CRAM    = 1                   ; MENU: the panel's colours are its own
.if .defined(REPLAY)
REPLAY_RAM    = $8800
.macro REPLAY_LOAD
        XRAM_TO_C64 REPLAY_DATA, REPLAY_RAM, REPLAY_DATA_LEN
.endmacro
.endif
.include "arena_core.inc"

; --- the display -----------------------------------------------------------
NSPR       = 8 + NB + PLAYERS       ; entries 0-3 ships, 4-7 explosions, 8- bullets, then the arrows
.assert NSPR * 8 <= 512, error, "sprtab is 512 bytes"
HUD_LINES  = 65                     ; the layers start here (text row 2 is line 67)
CAM_DX     = 160                    ; the camera keeps its ship at (160, 108)
CAM_DY     = 108
PAT_SHIP   = SHIP_V / 32
PAT_BULLET = BULLET_V / 32
PAT_BOOM   = BOOM_V / 32
PAT_ARROW  = ARROW_V / 32
GAME_CTRL  = VICX_CTRL_L0 | VICX_CTRL_L1 | VICX_CTRL_SPR | VICX_CTRL_BGTRANS

.code
main:
        ; text: black, the score line on rows 0-1
        ldx #0
:       lda #$20
        sta $0400,x
        sta $0500,x
        sta $0600,x
        sta $06E8,x
        lda #1
        sta $D800,x
        sta $D900,x
        sta $DA00,x
        sta $DAE8,x
        inx
        bne :-
        lda #0
        sta $D020
        sta $D021
        lda #11                         ; the menu's panel (ECM backgrounds 1-3:
        sta $D022                       ; opaque over the layers)
        lda #12
        sta $D023
        lda #6
        sta $D024

        lda #0
        sta VICX_CTRL
        XRAM_TO_VRAM BACK_TILES, BACK_TILES_V, BACK_TILES_LEN
        XRAM_TO_VRAM FRONT_TILES, FRONT_TILES_V, FRONT_TILES_LEN
        XRAM_TO_VRAM BACK_MAP, BACK_MAP_V, BACK_MAP_LEN
        XRAM_TO_VRAM FRONT_MAP, FRONT_MAP_V, FRONT_MAP_LEN
        XRAM_TO_VRAM SHIP_SPR, SHIP_V, SHIP_SPR_LEN
        XRAM_TO_VRAM BULLET_SPR, BULLET_V, BULLET_SPR_LEN
        XRAM_TO_VRAM BOOM_SPR, BOOM_V, BOOM_SPR_LEN
        XRAM_TO_VRAM BACK_PAL, VICX_PALETTE + 17 * 4, BACK_PAL_LEN
        XRAM_TO_VRAM FRONT_PAL, VICX_PALETTE + 128 * 4, FRONT_PAL_LEN
        XRAM_TO_VRAM SHIP_PALS, VICX_PALETTE + 32 * 4, SHIP_PALS_LEN
        XRAM_TO_VRAM BULLET_PAL, VICX_PALETTE + 97 * 4, BULLET_PAL_LEN
        XRAM_TO_VRAM BOOM_PAL, VICX_PALETTE + 113 * 4, BOOM_PAL_LEN
        XRAM_TO_C64 SOLID, SOLID_RAM, SOLID_LEN
        ; the opponent arrows: each player's colour (palette 0-15, the
        ; VIC-II's) where arrow_mask has a pixel
        VICX_P0_SET ARROW_V, VICX_STEP_1
        ldx #0
@acol:  lda pl_col,x
        sta t3                          ; right pixel
        asl
        asl
        asl
        asl
        sta t2                          ; left pixel
        ldy #0
@abyte: lda arrow_mask,y
        sta t0
        lda #4
        sta t1
@apix:  lda #0
        asl t0
        bcc :+
        ora t2
:       asl t0
        bcc :+
        ora t3
:       sta VICX_P0_DATA
        dec t1
        bne @apix
        iny
        bne @abyte
        inx
        cpx #PLAYERS
        bne @acol
        LAYER_SET VICX_LAYER0, VICX_LMODE_TILE8 | VICX_LMODE_TILE16, VICX_MAP_W64 | VICX_MAP_H64, FRONT_MAP_V, FRONT_TILES_V, 0, 0, 0, 0
        LAYER_SET VICX_LAYER1, VICX_LMODE_TILE4, VICX_MAP_W64 | VICX_MAP_H64, BACK_MAP_V, BACK_TILES_V, 0, 0, 0, 0
        ; order: sprites in front, then the VIC-II (the score line), the arena,
        ; the stars
        VICX_P0_SET VICX_ORDER, VICX_STEP_0
        lda #(3 << VICX_ORDER_SPR) | (2 << VICX_ORDER_VIC) | (1 << VICX_ORDER_L0) | (0 << VICX_ORDER_L1)
        sta VICX_P0_DATA
        ; descriptor 1: the sprite table, C64 RAM -> $20400, every frame
        DMA_DESC 1, VICX_DMA_COPY, VICX_DMA_SRC_C64 | VICX_DMA_DST_VRAM, sprtab, VICX_SPRITES, NSPR * 8, 0, 0, 0, 0, 0, VICX_DMA_NONE

        ldx #0                          ; our entries off
        txa
:       sta sprtab,x
        sta sprtab + $100,x
        inx
        bne :-
        ; the build's other entries (CAP_SPR of them, 0 = 256; at most 128): off
        VICX_P0_SET VICX_SPRITES + NSPR * 8, VICX_STEP_1
        lda VICX_CAP_SPR
        beq :+
        cmp #129
        bcc :++
:       lda #128
:       sec
        sbc #NSPR
        beq @nomore
        bcc @nomore
        tax
        lda #0
:       ldy #8
:       sta VICX_P0_DATA
        dey
        bne :-
        dex
        bne :--
@nomore:
        lda #$36                        ; the KERNAL in (its interrupt entry), BASIC out
        sta $01

        ldx #me - p_xl                  ; the display's own (sprtab is cleared above)
        lda #0
:       sta p_xl,x
        dex
        bpl :-
.if .defined(MENU)
        lda #0
        sta d011_ecm
        lda fl_on                       ; the fast loader's drive code resets the
        beq @nofl                       ; drive at its end: 3 s before the KERNAL
        ldx #150                        ; talks to it (ARENA.CFG)
:       lda $D012
        bne :-
:       lda $D012
        beq :-
        dex
        bne :--
@nofl:  jsr menu_start                  ; ARENA.CFG, the menu over a game of bots
.elseif .defined(NET)
        jsr game_clear                  ; nothing to show until the relay's START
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
        lda VICX_FRAME                  ; a different game each time (one C64: no one to agree with)
        eor #$5A
        sta rng
        lda $D012
        ora #1
        sta rng + 1
.endif
.ifdef AUTOPLAY
        lda #%1111                      ; every slot a bot
.else
        lda #%1110                      ; slots 1-3 are bots
.endif
        sta bots
        lda #%1111
        sta present
        jsr new_round
.endif
        jsr sfx_init                    ; the SID (arena_sfx.inc)
        jmp start_irq

start_irq:
        ; the raster interrupt, through the KERNAL's vector
        lda #<irq
        sta $0314
        lda #>irq
        sta $0315
        lda #$1B
.if .defined(MENU)
        ora d011_ecm                    ; (the menu's panel: extended background colours)
.endif
        sta $D011
        lda #47
        sta $D012
        lda #0
        sta irq_n
        sta newframe
        sta frame
        lda #1
        sta $D01A
        lda $D019
        sta $D019
        cli

; --- the frame loop ------------------------------------------------------------
loop:
:       lda newframe                    ; line 251
        beq :-
        lda #0
        sta newframe
        lda #1                          ; the table built last frame -> the engine
        sta VICX_DMA_CMD
        jsr set_scroll

        inc frame
        lda #0                          ; draws the step itself, unless one runs now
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
        bne @draw
        lda $DC00                       ; port 2, active low
        eor #$FF
        and #$1F
        sta in
        jsr game_step                   ; a step every second frame
        jsr hud
.endif
@draw:  jsr build_display
        jsr sfx_frame
        jsr cpu_end
        jmp loop

; --- the raster interrupt ------------------------------------------------------
irq:    lda $D019
        sta $D019
        ldx irq_n
        lda irq_ctrl,x
        sta VICX_CTRL
        lda irq_next,x
        sta $D012
        cpx #2
        bne :+
        inc newframe
:       inx
        cpx #3
        bne :+
        ldx #0
:       stx irq_n
        jmp $EA81                       ; the KERNAL: restore Y, X, A; RTI

; ===========================================================================
; The display: scroll registers and the sprite table for the next frame.
; ===========================================================================
; set_scroll: the camera worked out last frame -> both layers' scroll X/Y
set_scroll:
        VICX_P0_SET VICX_LAYER0 + VICX_L_SCROLLX, VICX_STEP_1
        lda cam_x
        sta VICX_P0_DATA
        lda cam_x + 1
        sta VICX_P0_DATA
        lda cam_y
        sta VICX_P0_DATA
        lda cam_y + 1
        sta VICX_P0_DATA
        VICX_P0_SET VICX_LAYER1 + VICX_L_SCROLLX, VICX_STEP_1
        lda cam_x + 1                   ; half speed: the stars are 512 wide, so
        lsr                             ; cam / 2 wraps where they do
        sta t0
        lda cam_x
        ror
        sta VICX_P0_DATA
        lda t0
        sta VICX_P0_DATA
        lda cam_y + 1
        lsr
        sta t0
        lda cam_y
        ror
        sta VICX_P0_DATA
        lda t0
        sta VICX_P0_DATA
        rts

; put_spr: tx, ty = world pixels of the sprite's centre, A = half its size,
; t2 = size code (XH bits 2-5) | flips, t3 = YH extra (on), (dp) = entry.
; Writes X, Y, sizes and on; off when nowhere near the screen. Keeps X.
put_spr:
        sta qx                          ; half size
        sec                             ; x = tx - cam_x - half, 10 bits
        lda tx
        sbc cam_x
        sta t0
        lda tx + 1
        sbc cam_x + 1
        sta t1
        sec
        lda t0
        sbc qx
        sta t0
        lda t1
        sbc #0
        and #3
        sta t1
        ; on screen when (x + 2 half) & 1023 < 320 + 2 half
        lda qx
        asl
        sta qy                          ; size
        clc
        lda t0
        adc qy
        sta sp
        lda t1
        adc #0
        and #3
        beq @xin
        cmp #1
        bne @off
        lda sp
        sec
        sbc qy
        bcc @xin                        ; under 256 + size: on
        cmp #64                         ; 256 + 64 = 320
        bcs @off
@xin:   ldy #0
        lda t0
        sta (dp),y
        iny
        lda t1
        ora t2
        sta (dp),y
        sec                             ; y = ty - cam_y - half
        lda ty
        sbc cam_y
        sta t0
        lda ty + 1
        sbc cam_y + 1
        sta t1
        sec
        lda t0
        sbc qx
        sta t0
        lda t1
        sbc #0
        and #3
        sta t1
        clc                             ; on screen when (y + size) & 1023 < 200 + size
        lda t0
        adc qy
        sta sp
        lda t1
        adc #0
        and #3
        bne @off
        lda sp
        sec
        sbc qy
        bcc :+                          ; y + size < size: wrapped from above, on
        cmp #200
        bcs @off
:       ldy #2
        lda t0
        sta (dp),y
        iny
        lda t1
        ora t3
        sta (dp),y
        rts
@off:   ldy #3
        lda #0
        sta (dp),y
        rts

build_display:
.if .defined(MENU)
        lda mode                        ; the menu: the camera drifts (pan_cam)
        bne :+
        jsr pan_cam
        jmp @cam
:
.endif
        ; the camera: this machine's ship at (CAM_DX, CAM_DY)
        ldx me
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

@cam:   ; entries 0-3: the ships; 4-7: their explosions
        ldx #0
@ship:  stx cur
        txa                             ; entry = slot
        asl
        asl
        asl
        jsr dp_at
        lda present
        and bit_of,x
        beq @noship
        lda s_dead,x
        bne @noship
        lda s_inv,x                     ; invulnerable: blink
        and #2
        bne @noship
        jsr ship_px
        ldy s_head,x
        lda spr_flip,y
        ora #VICX_SW_32 | VICX_SH_32
        sta t2
        lda #VICX_S_ON
        sta t3
        lda spr_frame,y                 ; pattern: frame * 16 (512 bytes)
        asl
        asl
        asl
        asl
        clc
        adc #<PAT_SHIP
        ldy #4
        sta (dp),y
        iny
        lda #>PAT_SHIP
        adc #0
        sta (dp),y
        iny
        txa                             ; bank 2 + slot, 4-bit
        clc
        adc #2
        sta (dp),y
        lda #16
        jsr put_spr
        jmp @boom
@noship:
        ldy #3
        lda #0
        sta (dp),y
@boom:  txa                             ; entry 4 + slot
        asl
        asl
        asl
        adc #32
        jsr dp_at
        lda #DEAD_STEPS                 ; frames 0-3 over the first 32 steps
        sec
        sbc s_dead,x
        cmp #32
        bcs @noboom
        lsr
        lsr
        lsr
        asl
        asl
        asl
        asl
        clc
        adc #<PAT_BOOM
        ldy #4
        sta (dp),y
        iny
        lda #>PAT_BOOM
        adc #0
        sta (dp),y
        iny
        lda #7
        sta (dp),y
        lda s_xl,x
        sta tx
        lda s_xh,x
        sta tx + 1
        lda s_yl,x
        sta ty
        lda s_yh,x
        sta ty + 1
        jsr to_px
        lda #VICX_SW_32 | VICX_SH_32
        sta t2
        lda #VICX_S_ON
        sta t3
        lda #16
        jsr put_spr
        jmp :+
@noboom:
        ldy #3
        lda #0
        sta (dp),y
:       ldx cur
        inx
        cpx #PLAYERS
        beq :+
        jmp @ship
:
        ; entries 8-39: the bullets, drawn half a step back when `half'
        lda #64
        jsr dp_at
        ldx #0
@bul:   lda b_life,x
        bne :+
        ldy #3
        sta (dp),y
        jmp @bnext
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
        beq :+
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
:       jsr to_px
        txa                             ; pattern: the owner's colour
        lsr
        lsr
        lsr
        clc
        adc #<PAT_BULLET
        ldy #4
        sta (dp),y
        iny
        lda #>PAT_BULLET
        adc #0
        sta (dp),y
        iny
        lda #6
        sta (dp),y
        lda #VICX_SW_8 | VICX_SH_8
        sta t2
        lda #VICX_S_ON
        sta t3
        lda #4
        jsr put_spr
        ldx cur
@bnext: clc
        lda dp
        adc #8
        sta dp
        bcc :+
        inc dp + 1
:       inx
        cpx #NB
        beq :+
        jmp @bul
:       ; entries 8 + NB on: the opponent arrows (dp is there)
        jsr arrows
        ldx #0
@arw:   lda arr_d,x
        bpl :+
        ldy #3
        lda #0
        sta (dp),y
        beq @anext
:       sta t0                          ; pattern: (colour * 8 + direction) * 4
        txa
        asl
        asl
        asl
        adc t0
        asl
        asl
        adc #<PAT_ARROW
        ldy #4
        sta (dp),y
        iny
        lda #>PAT_ARROW
        adc #0
        sta (dp),y
        iny
        lda #0                          ; palette bank 0
        sta (dp),y
        sec                             ; its corner: the centre - 8
        lda arr_xl,x
        sbc #8
        ldy #0
        sta (dp),y
        lda arr_xh,x
        sbc #0
        ora #VICX_SW_16 | VICX_SH_16
        iny
        sta (dp),y
        lda arr_y,x
        sec
        sbc #8
        iny
        sta (dp),y
        lda #VICX_S_ON
        iny
        sta (dp),y
@anext: clc
        lda dp
        adc #8
        sta dp
        bcc :+
        inc dp + 1
:       inx
        cpx #PLAYERS
        bne @arw
        rts

.if .defined(MENU)
; panel_on, panel_off: the menu's panel is text rows 3-21 in extended
; background colour mode, over the arena, and the VIC-II in front of the
; sprites while it shows
panel_on:
        lda #$40
        ldx #(2 << VICX_ORDER_SPR) | (3 << VICX_ORDER_VIC) | (1 << VICX_ORDER_L0) | (0 << VICX_ORDER_L1)
        bne panel_set
; disk_quiet, disk_resume: no raster interrupt while the KERNAL uses the
; disk; the layers off, so the picture is the text screen and the panel
disk_quiet:
        lda #0
        sta $D01A
        sta VICX_CTRL
        rts
disk_resume:
        lda $D019
        sta $D019
        lda #1
        sta $D01A
        rts
panel_off:
        jsr pnl_wipe
        lda #0
        ldx #(3 << VICX_ORDER_SPR) | (2 << VICX_ORDER_VIC) | (1 << VICX_ORDER_L0) | (0 << VICX_ORDER_L1)
panel_set:
        sta d011_ecm
        ora #$1B
        sta $D011
        stx t0
        VICX_P0_SET VICX_ORDER, VICX_STEP_0
        lda t0
        sta VICX_P0_DATA
        rts
.endif

.rodata
irq_ctrl:   .byte 0, GAME_CTRL, GAME_CTRL   ; set at lines 47, HUD_LINES, 251
irq_next:   .byte HUD_LINES, 251, 47
.code
dp_at:  clc                             ; dp = sprtab + A
        adc #<sprtab
        sta dp
        lda #>sprtab
        adc #0
        sta dp + 1
        rts

.bss
bss_end:
.if .defined(REPLAY)
.assert bss_end <= REPLAY_RAM, lderror, "the variables reach the replay"
.endif
frame:    .res 1
newframe: .res 1
d011_ecm: .res 1                        ; MENU: $40 while the panel shows
irq_n:    .res 1
sprtab:   .res 512                      ; built here, DMA'd to $20400 at line 251
