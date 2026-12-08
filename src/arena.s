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
LD_IN        = $3E00                ; the loader's buffer, above this program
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
.assert BACK_TILES_V + BACK_TILES_LEN <= FRONT_TILES_V, error, "back tiles overrun"
.assert FRONT_TILES_V + FRONT_TILES_LEN <= BACK_MAP_V, error, "front tiles overrun"
.assert BACK_MAP_LEN = 8192 && FRONT_MAP_LEN = 8192, error, "maps are 64x64"
.assert SHIP_V + SHIP_SPR_LEN <= BULLET_V, error, "ship frames overrun"
.assert BOOM_V + BOOM_SPR_LEN <= $10000, error, "explosions overrun"

SOLID_RAM     = $C000               ; 64x64 bytes, 1 = solid (from XRAM)
.assert SOLID_LEN = 4096, error, "the solid map is 64x64"

; --- the game ------------------------------------------------------------
PLAYERS    = 4
BULLETS    = 8                      ; per player
NB         = PLAYERS * BULLETS
SHOT_LIFE  = 22                     ; steps
SHOT_COOL  = 5                      ; steps between shots
TURN_STEPS = 2                      ; steps a heading while turning (16 headings)
DEAD_STEPS = 40                     ; explosion, then a gap, then respawn
SAFE_STEPS = 50                     ; invulnerable after a respawn
WIN_SCORE  = 10
ROUND_MIN  = 3                      ; minutes
OVER_STEPS = 125                    ; the "wins" message before a new round
HIT_R      = 768                    ; bullet hits a ship within 12 px (1/64 px units)
.assert (2 * HIT_R) .mod 256 = 0, error, "HIT_R: the test compares high bytes"
BODY_R     = 576                    ; a ship's corners, 9 px from its centre

; --- the display -----------------------------------------------------------
NSPR       = 8 + NB                 ; entries 0-3 ships, 4-7 explosions, 8- bullets
HUD_LINES  = 65                     ; the layers start here (text row 2 is line 67)
CAM_DX     = 160                    ; the camera keeps its ship at (160, 108)
CAM_DY     = 108
PAT_SHIP   = SHIP_V / 32
PAT_BULLET = BULLET_V / 32
PAT_BOOM   = BOOM_V / 32
GAME_CTRL  = VICX_CTRL_L0 | VICX_CTRL_L1 | VICX_CTRL_SPR | VICX_CTRL_BGTRANS

; zero page (BASIC's; the KERNAL's interrupt path that runs here is only
; the register save and restore)
zp         = $10
tx         = zp + 0                 ; 2: scratch position
ty         = zp + 2                 ; 2
qx         = zp + 4                 ; high byte of a position to test
qy         = zp + 5
sp         = zp + 6                 ; 2: solid map pointer
t0         = zp + 8
t1         = zp + 9
t2         = zp + 10
t3         = zp + 11
dp         = zp + 12                ; 2: sprite table pointer
cur        = zp + 14                ; the ship or bullet being worked on
best       = zp + 15
bestd      = zp + 16
r_row      = zp + 17                ; 2: REPLAY: the next step's bytes
r_sum      = zp + 19                ; 2: REPLAY: the next expected checksum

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
.if .defined(NET)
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
        jmp start_irq

; game_clear: the whole game state from zero (RAM after power-on differs
; between machines, and lockstep needs every byte alike); then a caller sets
; rng, present and bots and calls new_round
game_clear:                             ; exactly the state: the network's
        ldx #0                          ; variables follow it (whole pages
        txa                             ; once wiped the socket's handle)
:       sta state_start,x               ; two 256-byte runs that overlap
        sta state_end - 256,x
        inx
        bne :-
        rts
.assert state_end - state_start >= 256 && state_end - state_start <= 512, error, "game_clear: state size"

start_irq:
        ; the raster interrupt, through the KERNAL's vector
        lda #<irq
        sta $0314
        lda #>irq
        sta $0315
        lda #$1B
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
.if .defined(NET)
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
; The game step. in[] holds the players' joystick bytes (from the joystick,
; the relay or a replay; ABSENT $FF: that player has left); the step makes
; the bots' own. Sets `half', so the next frame draws halfway into it.
; ===========================================================================
game_step:
        ldx #PLAYERS - 1                ; where the ships were (for the display)
:       lda s_xl,x
        sta p_xl,x
        lda s_xh,x
        sta p_xh,x
        lda s_yl,x
        sta p_yl,x
        lda s_yh,x
        sta p_yh,x
        dex
        bpl :-

        lda #1
        sta half
        ldx #PLAYERS - 1                ; a player who has left: gone for good
:       lda in,x
        cmp #$FF
        bne :+
        lda bit_of,x
        eor #$FF
        and present
        sta present
:       dex
        bpl :--
        ldx #0
:       lda bots
        and bit_of,x
        beq :+
        jsr bot_input
:       inx
        cpx #PLAYERS
        bne :--

        inc step
        bne :+
        inc step + 1
:
        lda over                        ; round over: wait, then a new round
        beq @play
        dec over
        bne :+
        jsr new_round
:       rts

@play:  ldx #0
:       stx cur
        lda present
        and bit_of,x
        beq :+
        jsr ship_step
:       ldx cur
        inx
        cpx #PLAYERS
        bne :--
        jsr bullets_step

        dec t_frac                      ; the clock: 25 steps a second
        bne @done
        lda #25
        sta t_frac
        sed
        lda t_sec
        sec
        sbc #1
        bcs :+
        lda t_min
        sbc #0                          ; (carry clear: one more off)
        sta t_min
        lda #$59
:       sta t_sec
        cld
        lda t_sec
        ora t_min
        bne @done
        jsr round_over                  ; time is up
@done:  rts

; --- one ship (X = slot) ---------------------------------------------------
ship_step:
        lda s_dead,x
        beq @alive
        dec s_dead,x
        bne :+
        jsr respawn
:       rts
@alive: lda #0
        sta t3                          ; 1 while thrusting
        lda s_inv,x
        beq :+
        dec s_inv,x
:       lda s_cool,x
        beq :+
        dec s_cool,x
:
        lda in,x                        ; right turns clockwise, left back:
        and #%1100                      ; at once, then every TURN_STEPS
        beq @noturn
        cmp #%1100
        beq @noturn
        ldy s_turn,x                    ; (sets Z)
        beq @turn
        dec s_turn,x
        jmp @turned
@noturn:
        lda #0
        sta s_turn,x
        beq @turned
@turn:  tay
        lda #TURN_STEPS - 1
        sta s_turn,x
        tya
        cmp #%1000
        bne :+
        inc s_head,x
:       cmp #%0100
        bne :+
        dec s_head,x
:       lda s_head,x
        and #15
        sta s_head,x
@turned:
        lda in,x                        ; down brakes: the drag four times over
        and #2
        beq @nobrake
        lda #4
        sta t2
:       jsr drag
        dec t2
        bne :-
        beq @move
@nobrake:
        lda in,x                        ; up thrusts where the ship points
        and #1
        beq @coast
        inc t3
        ldy s_head,x
        clc
        lda s_vxl,x
        adc acc_x_lo,y
        sta s_vxl,x
        lda s_vxh,x
        adc acc_x_hi,y
        sta s_vxh,x
        clc
        lda s_vyl,x
        adc acc_y_lo,y
        sta s_vyl,x
        lda s_vyh,x
        adc acc_y_hi,y
        sta s_vyh,x
@coast: jsr drag
@move:

        ; move in x: blocked -> bounce back at half speed
        clc
        lda s_xl,x
        adc s_vxl,x
        sta tx
        lda s_xh,x
        adc s_vxh,x
        sta tx + 1
        lda s_yl,x
        sta ty
        lda s_yh,x
        sta ty + 1
        jsr body_blocked
        ldx cur
        bcc :+
        jsr bounce_x
        jmp @movey
:       lda tx
        sta s_xl,x
        lda tx + 1
        sta s_xh,x
@movey: clc
        lda s_yl,x
        adc s_vyl,x
        sta ty
        lda s_yh,x
        adc s_vyh,x
        sta ty + 1
        lda s_xl,x
        sta tx
        lda s_xh,x
        sta tx + 1
        jsr body_blocked
        ldx cur
        bcc :+
        jsr bounce_y
        jmp @fire
:       lda ty
        sta s_yl,x
        lda ty + 1
        sta s_yh,x

@fire:  lda in,x
        and #$10
        beq @done
        lda s_cool,x
        bne @done
        txa                             ; a free bullet of this ship's eight
        asl
        asl
        asl
        tay
        lda #BULLETS
        sta t2
:       lda b_life,y
        beq @shot
        iny
        dec t2
        bne :-
        rts                             ; all eight in flight
@shot:  lda #SHOT_COOL
        sta s_cool,x
        lda #SHOT_LIFE
        sta b_life,y
        sty t3
        lda s_head,x
        tay                             ; Y = heading, t3 = bullet
        clc
        lda s_xl,x
        adc nose_x_lo,y
        sta t0
        lda s_xh,x
        adc nose_x_hi,y
        sta t1
        clc
        lda s_yl,x
        adc nose_y_lo,y
        sta tx
        lda s_yh,x
        adc nose_y_hi,y
        sta tx + 1
        lda shot_x_lo,y
        pha
        lda shot_x_hi,y
        pha
        lda shot_y_lo,y
        pha
        lda shot_y_hi,y
        ldy t3
        sta b_vyh,y
        pla
        sta b_vyl,y
        pla
        sta b_vxh,y
        pla
        sta b_vxl,y
        lda t0
        sta b_xl,y
        lda t1
        sta b_xh,y
        lda tx
        sta b_yl,y
        lda tx + 1
        sta b_yh,y
@done:  rts

; v -= v / 32 for ship X (t3 = 1 while thrusting: a crawl the drag would
; never end stops only when not thrusting). Keeps X and t2.
drag:   lda s_vxh,x
        sta t1
        lda s_vxl,x
        sta t0
        jsr asr5
        bcc @subx
        lda t3
        bne @dragy
        lda #0
        sta s_vxl,x
        sta s_vxh,x
        beq @dragy
@subx:  sec
        lda s_vxl,x
        sbc t0
        sta s_vxl,x
        lda s_vxh,x
        sbc t1
        sta s_vxh,x
@dragy: lda s_vyh,x
        sta t1
        lda s_vyl,x
        sta t0
        jsr asr5
        bcc @suby
        lda t3
        bne @done
        lda #0
        sta s_vyl,x
        sta s_vyh,x
        beq @done
@suby:  sec
        lda s_vyl,x
        sbc t0
        sta s_vyl,x
        lda s_vyh,x
        sbc t1
        sta s_vyh,x
@done:  rts

; t1:t0 = t1:t0 >> 5, arithmetic. Carry set when that is 0 or -1: the
; speed is under 32/64 px a step, a crawl the drag alone would never end.
; Keeps X.
asr5:   ldy #5
:       lda t1
        cmp #$80
        ror t1
        ror t0
        dey
        bne :-
        lda t1
        bne :+
        lda t0
        beq @stop
        clc
        rts
:       cmp #$FF
        bne :+
        lda t0
        cmp #$FF
        beq @stop
:       clc
        rts
@stop:  sec
        rts

bounce_x:                               ; v = -v / 2
        lda s_vxh,x
        sta t1
        lda s_vxl,x
        sta t0
        jsr asr1neg
        lda t0
        sta s_vxl,x
        lda t1
        sta s_vxh,x
        rts
bounce_y:
        lda s_vyh,x
        sta t1
        lda s_vyl,x
        sta t0
        jsr asr1neg
        lda t0
        sta s_vyl,x
        lda t1
        sta s_vyh,x
        rts
asr1neg:                                ; t1:t0 = -(t1:t0 >> 1)
        lda t1
        cmp #$80
        ror t1
        ror t0
        sec
        lda #0
        sbc t0
        sta t0
        lda #0
        sbc t1
        sta t1
        rts

; body_blocked: carry set when any of nine points of a ship centred at
; (tx, ty) is in a solid cell: the corners, the edges' middles and the
; centre, at most 9 px apart, so a 16 px cell cannot slip between them
; (the corners alone are 18 px apart, and a one-cell rock could). Uses X, Y.
body_blocked:
        sec                             ; high bytes of tx - R, tx, tx + R
        lda tx
        sbc #<BODY_R
        lda tx + 1
        sbc #>BODY_R
        sta bb_x
        lda tx + 1
        sta bb_x + 1
        clc
        lda tx
        adc #<BODY_R
        lda tx + 1
        adc #>BODY_R
        sta bb_x + 2
        sec                             ; and of ty - R, ty, ty + R
        lda ty
        sbc #<BODY_R
        lda ty + 1
        sbc #>BODY_R
        sta bb_y
        lda ty + 1
        sta bb_y + 1
        clc
        lda ty
        adc #<BODY_R
        lda ty + 1
        adc #>BODY_R
        sta bb_y + 2
        ldx #2
@row:   lda bb_y,x
        sta qy
        lda #2
        sta bb_i
@col:   ldy bb_i
        lda bb_x,y
        sta qx
        jsr solid_q
        bne @yes
        dec bb_i
        bpl @col
        dex
        bpl @row
        clc
        rts
@yes:   sec
        rts

; solid_q: A = the solid map at the cell holding high bytes (qx, qy): a
; cell is 16 px = 4 high-byte units. Z clear when solid. Uses Y.
solid_q:
        lda qy
        lsr
        lsr
        lsr
        lsr
        ora #>SOLID_RAM
        sta sp + 1
        lda qy
        and #$0C
        asl
        asl
        asl
        asl
        sta sp
        lda qx
        lsr
        lsr
        tay
        lda (sp),y
        rts

; --- the bullets -------------------------------------------------------------
bullets_step:
        ldx #NB - 1
@next:  lda b_life,x
        beq @skip
        dec b_life,x
        beq @skip
        clc
        lda b_xl,x
        adc b_vxl,x
        sta b_xl,x
        lda b_xh,x
        adc b_vxh,x
        sta b_xh,x
        sta qx
        clc
        lda b_yl,x
        adc b_vyl,x
        sta b_yl,x
        lda b_yh,x
        adc b_vyh,x
        sta b_yh,x
        sta qy
        jsr solid_q
        beq :+
        lda #0                          ; into a wall
        sta b_life,x
        beq @skip
:       stx cur
        jsr bullet_hits
        ldx cur
@skip:  dex
        bpl @next
        rts

; bullet X against the other ships
bullet_hits:
        txa
        lsr
        lsr
        lsr
        sta t2                          ; its owner
        ldy #PLAYERS - 1
@ship:  cpy t2
        beq @no
        lda s_dead,y
        ora s_inv,y
        bne @no
        lda present
        and bit_of,y
        beq @no
        sec                             ; |bx - sx| < HIT_R: (bx - sx + HIT_R) < 2 HIT_R
        lda b_xl,x
        sbc s_xl,y
        sta t0
        lda b_xh,x
        sbc s_xh,y
        sta t1
        clc
        lda t0
        adc #<HIT_R
        lda t1
        adc #>HIT_R
        cmp #>(2 * HIT_R)
        bcs @no
        sec
        lda b_yl,x
        sbc s_yl,y
        sta t0
        lda b_yh,x
        sbc s_yh,y
        sta t1
        clc
        lda t0
        adc #<HIT_R
        lda t1
        adc #>HIT_R
        cmp #>(2 * HIT_R)
        bcs @no
        ; hit: the bullet goes, the ship explodes, the owner scores
        lda #0
        sta b_life,x
        lda #DEAD_STEPS
        sta s_dead,y
        lda #0
        sta s_vxl,y
        sta s_vxh,y
        sta s_vyl,y
        sta s_vyh,y
        ldy t2
        lda s_score,y
        clc
        adc #1
        sta s_score,y
        cmp #WIN_SCORE
        bcc :+
        jsr round_over
:       rts
@no:    dey
        bpl @ship
        rts

; --- respawn (X = slot): the spawn point farthest from the other ships ------
respawn:
        stx cur
        lda #0
        sta bestd
        sta best
        ldy #SPAWNS - 1
@pt:    lda #$FF                        ; nearest other ship, in 4 px units (max of |dx|, |dy|)
        sta t3
        ldx #PLAYERS - 1
@other: cpx cur
        beq @skip
        lda present
        and bit_of,x
        beq @skip
        lda s_dead,x
        bne @skip
        sec
        lda spawn_x_hi,y
        sbc s_xh,x
        bpl :+
        eor #$FF
        clc
        adc #1
:       sta t0
        sec
        lda spawn_y_hi,y
        sbc s_yh,x
        bpl :+
        eor #$FF
        clc
        adc #1
:       cmp t0
        bcs :+
        lda t0
:       cmp t3
        bcs @skip
        sta t3
@skip:  dex
        bpl @other
        lda t3
        cmp bestd
        bcc :+
        sta bestd
        sty best
:       dey
        bpl @pt
        ldy best
        ldx cur
place:                                  ; X = slot, Y = spawn point
        lda spawn_x_lo,y
        sta s_xl,x
        sta p_xl,x
        lda spawn_x_hi,y
        sta s_xh,x
        sta p_xh,x
        lda spawn_y_lo,y
        sta s_yl,x
        sta p_yl,x
        lda spawn_y_hi,y
        sta s_yh,x
        sta p_yh,x
        lda #0
        sta s_vxl,x
        sta s_vxh,x
        sta s_vyl,x
        sta s_vyh,x
        sta s_dead,x
        sta s_cool,x
        sta s_head,x
        lda #SAFE_STEPS
        sta s_inv,x
        rts

; --- rounds ------------------------------------------------------------------
new_round:
        ldx #PLAYERS - 1
:       txa                             ; slot n starts at spawn point 2n
        asl
        tay
        jsr place
        lda #0
        sta s_score,x
        sta bot_wait,x
        dex
        bpl :-
        ldx #NB - 1
        lda #0
:       sta b_life,x
        dex
        bpl :-
        lda #ROUND_MIN
        sta t_min
        lda #0
        sta t_sec
        sta over
        lda #25
        sta t_frac
        rts

round_over:
        lda #OVER_STEPS
        sta over
        rts

; --- the bots (X = slot): chase ship 0, shoot when lined up, wander now and then
; bot_aim picks a stick direction as if the ship flew where the stick points;
; bot_input turns that into the player's controls: turn the short way round,
; thrust when facing it or one heading off.
bot_input:
        jsr bot_aim
        lda in,x
        and #$10
        sta t2
        lda in,x
        and #$0F
        tay
        lda joy_head,y
        bmi :+                          ; no direction: coast
        sec
        sbc s_head,x
        and #15
        tay
        lda bot_turn,y
        ora t2
        sta t2
:       lda t2
        sta in,x
        rts
bot_turn:                               ; by (wanted - heading) & 15
        .byte 1, 9, 8, 8, 8, 8, 8, 8, 8, 4, 4, 4, 4, 4, 4, 5

bot_aim:
        stx cur
        jsr rng_next
        lda bot_wait,x
        beq @think
        dec bot_wait,x
        lda bot_dir,x
        sta in,x
        rts
@think: lda rng
        and #63
        bne @chase
        lda rng + 1                     ; wander for 12-27 steps
        and #15
        clc
        adc #12
        sta bot_wait,x
        lda rng + 1
        lsr
        lsr
        lsr
        lsr
        and #7
        tay
        lda wander_dirs,y
        sta bot_dir,x
        sta in,x
        rts
@chase: lda #0
        sta in,x
        tay                             ; the target: ship 0, or ship 1 for slot 0
        cpx #0
        bne :+
        iny
:       lda s_dead,y
        beq :+
        jmp @done                       ; nothing to chase: drift
:
        sec                             ; dx, dy to ship 0 in 4 px units, signed
        lda s_xh,y
        sbc s_xh,x
        sta t0
        sec
        lda s_yh,y
        sbc s_yh,x
        sta t1
        lda #0
        sta t2                          ; joystick bits
        lda t0
        bmi :+
        cmp #3
        bcc :++
        lda #8                          ; right
        sta t2
        bne :++
:       cmp #$FD + 1
        bcs :+
        lda #4                          ; left
        sta t2
:       lda t1
        bmi :+
        cmp #3
        bcc :++
        lda t2
        ora #2                          ; down
        sta t2
        bne :++
:       cmp #$FD + 1
        bcs :+
        lda t2
        ora #1                          ; up
        sta t2
:
        lda t0                          ; |dx|, |dy|
        bpl :+
        eor #$FF
        clc
        adc #1
:       sta t0
        lda t1
        bpl :+
        eor #$FF
        clc
        adc #1
:       sta t1
        cmp #12                         ; close: back off
        bcs :+
        lda t0
        cmp #12
        bcs :+
        lda t2                          ; (up+down or left+right cancel out)
        eor #%1111
        sta t2
:       lda t2
        sta in,x
        lda t0                          ; lined up (a row, a column)? fire sometimes
        cmp #4
        bcc @fire
        lda t1
        cmp #4
        bcs @done
@fire:  lda rng
        and #%110
        bne @done
        lda in,x
        ora #$10
        sta in,x
@done:  ldx cur
        rts

; 16-bit xorshift (7, 9, 8), after John Metcalf's 6502 version
rng_next:
        lda rng + 1
        lsr
        lda rng
        ror
        eor rng + 1
        sta rng + 1
        ror
        eor rng
        sta rng
        eor rng + 1
        sta rng + 1
        rts

; state_sum: a 16-bit checksum of the game state (for M3), in t1:t0
state_sum:
        lda #<state_start
        sta sp
        lda #>state_start
        sta sp + 1
        lda #0
        sta t0
        sta t1
        lda #<(state_end - state_start)
        sta t2
        lda #>(state_end - state_start)
        sta t3
        ldy #0
@byte:  lda (sp),y
        clc
        adc t0
        sta t0
        lda t1
        rol                             ; the carry in: the order matters
        adc #0
        sta t1
        eor t0
        sta t0
        iny
        bne :+
        inc sp + 1
:       lda t2
        bne :+
        dec t3
:       dec t2
        lda t2
        ora t3
        bne @byte
        rts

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

; ship_px: X = slot -> tx, ty = where to draw it in world pixels (10 bits),
; halfway from its last position when `half' is set
ship_px:
        lda s_xl,x
        sta tx
        lda s_xh,x
        sta tx + 1
        lda s_yl,x
        sta ty
        lda s_yh,x
        sta ty + 1
        lda half
        beq @px
        sec                             ; tx = p + (s - p) / 2
        lda tx
        sbc p_xl,x
        sta t0
        lda tx + 1
        sbc p_xh,x
        cmp #$80
        ror
        sta t1
        ror t0
        clc
        lda p_xl,x
        adc t0
        sta tx
        lda p_xh,x
        adc t1
        sta tx + 1
        sec
        lda ty
        sbc p_yl,x
        sta t0
        lda ty + 1
        sbc p_yh,x
        cmp #$80
        ror
        sta t1
        ror t0
        clc
        lda p_yl,x
        adc t0
        sta ty
        lda p_yh,x
        adc t1
        sta ty + 1
@px:    jmp to_px

; to_px: tx, ty in 1/64 px -> pixels (10 bits)
to_px:  lda tx + 1
        sta t0
        lda tx
        asl
        rol t0
        asl
        rol t0                          ; t0 = bits 6-13
        lda tx + 1
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        sta tx + 1
        lda t0
        sta tx
        lda ty + 1
        sta t0
        lda ty
        asl
        rol t0
        asl
        rol t0
        lda ty + 1
        lsr
        lsr
        lsr
        lsr
        lsr
        lsr
        sta ty + 1
        lda t0
        sta ty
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

        ; entries 0-3: the ships; 4-7: their explosions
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
:       rts

.if .defined(NET)
; ===========================================================================
; The network (NET builds): the relay's protocol (notes/arena.md 1.6) over
; the Ultimate Command Interface's network target, one UDP socket. A command
; runs while the C64 draws: net_poll starts one, a later frame collects its
; reply (a READ with nothing there takes 40 ms). It alternates: an INPUT
; (HELLO before the game) every second frame, a READ otherwise.
; ===========================================================================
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
NS_IDLE    = 0
NS_WRITE   = 1
NS_READ    = 2
RING       = 64                         ; steps held ahead

net_init:
        ldx #rlen - handle              ; the network's variables from zero
        lda #0
:       sta handle,x
        dex
        bpl :-
        lda UCI_CMD
        cmp #$C9
        beq :+
        ldx #<m_nouci
        ldy #>m_nouci
        jmp net_fail
:       lda #CT_ABORT | CT_CLRERR
        sta UCI_CTRL
        ldx #0                          ; wait for idle (a while at most)
        ldy #0
:       lda UCI_CTRL
        and #ST_STATE
        beq :+
        dex
        bne :-
        dey
        bne :-
:       ldx #<c_ident                   ; IDENTIFY first, as the M0 probe does
        ldy #>c_ident
        jsr uci_issue
:       jsr uci_ready
        bcc :-
        jsr uci_collect
        lda #3                          ; open, up to three tries (the first
        sta t2                          ; command after UCI was switched on
@open:  ldx #<c_open                    ; failed once on the C64U)
        ldy #>c_open
        jsr uci_issue
:       jsr uci_ready
        bcc :-
        jsr uci_collect
        lda sbuf
        cmp #'0'
        bne @retry
        lda sbuf + 1
        cmp #'0'
        beq @opened
@retry: dec t2
        beq @fail
        lda #CT_ABORT | CT_CLRERR
        sta UCI_CTRL
:       lda UCI_CTRL
        and #ST_STATE
        bne :-
        beq @open
@opened:
        lda rbuf
        sta handle
        ldx #RING - 1                   ; no step held
:       txa
        eor #$80
        sta tag,x
        dex
        bpl :-
        lda #NS_IDLE
        sta ns
        lda #25                         ; a HELLO at once
        sta nf_send
        ldx #<m_join
        ldy #>m_join
        jmp net_msg
@fail:  ldx #<m_nonet
        ldy #>m_nonet
        jsr net_msg
        ldx #0                          ; and the status after it
:       lda sbuf,x
        beq :+
        jsr petscii_sc
        sta $0400 + 40 + 14,x
        inx
        cpx #20
        bne :-
:       lda #1
        sta netdead
        rts

net_fail:
        jsr net_msg
        lda #1
        sta netdead
        rts

; net_msg: the text at Y:X (screen codes, 0-ended) on row 1 from column 2,
; the rest of columns 2-31 cleared
net_msg:
        stx sp
        sty sp + 1
        ldy #0
:       lda (sp),y
        beq :+
        sta $0400 + 40 + 2,y
        iny
        bne :-
:       lda #$20
:       cpy #30
        bcs :+
        sta $0400 + 40 + 2,y
        iny
        bne :-
:       rts

petscii_sc:                             ; ASCII letters, digits, ',' and ':' -> screen codes
        cmp #$60
        bcc :+
        sbc #$20
:       cmp #$40
        bcc :+
        and #$3F
:       rts

; --- each frame ----------------------------------------------------------------
net_frame:
        lda netdead
        bne @out
        inc nf_send
        inc nf_step
        jsr net_poll
        lda started
        beq @out
        sec                             ; backlog = held - played (at most RING)
        lda held
        sbc played
        sta t3
        lda playing
        bne :+
        lda t3                          ; start once `delay' steps are in
        cmp delay
        bcc @out
        lda #1
        sta playing
:       lda t3
        beq @out                        ; nothing to play: wait
        cmp #2
        bcc :+
        sbc #2                          ; (carry set)
        cmp delay
        bcs @play                       ; more than delay + 1 behind: catch up now
:       lda nf_step
        cmp #2
        bcc @out
@play:  jmp play_step
@out:   rts

play_step:
        lda played                      ; the step's four bytes -> in[]
        and #RING - 1
        tax
        asl
        asl
        tay
        lda ring,y
        sta in
        lda ring + 1,y
        sta in + 1
        lda ring + 2,y
        sta in + 2
        lda ring + 3,y
        sta in + 3
        lda played                      ; that slot is free
        eor #$80
        sta tag,x
        jsr game_step
        inc played
        bne :+
        inc played + 1
:       lda #0
        sta nf_step
        lda sumc                        ; a checksum after steps 0, 25, 50, ...
        bne :+
        jsr state_sum
        sec
        lda played
        sbc #1
        sta sum_step
        lda played + 1
        sbc #0
        sta sum_step + 1
        lda t0
        sta sum_val
        lda t1
        sta sum_val + 1
:       inc sumc
        lda sumc
        cmp #25
        bcc :+
        lda #0
        sta sumc
:       jmp hud

net_poll:
        lda ns
        beq @issue
        jsr uci_ready
        bcc @out
        jsr uci_collect
        lda ns
        cmp #NS_READ
        bne :+
        jsr on_read
:       lda #NS_IDLE
        sta ns
@issue: lda started
        bne @input
        lda nf_send                     ; before the game: HELLO twice a second
        cmp #25
        bcc @read
        jmp send_hello
@input: lda nf_send
        cmp #2
        bcc @read
        jmp send_input
@read:  lda #NET_T
        sta cbuf + 1
        lda #N_READ
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        lda #250                        ; (the reply: 2 bytes of count and this, in 255)
        sta cbuf + 4
        lda #0
        sta cbuf + 5
        lda #5
        sta cbuf
        lda #NS_READ
        sta ns
        ldx #<cbuf
        ldy #>cbuf
        jmp uci_issue
@out:   rts

send_hello:
        ldx #0
:       lda hello,x
        sta cbuf + 4,x
        inx
        cpx #10
        bne :-
        lda #3 + 10
        jmp send_cbuf

send_input:
        lda #'I'
        sta cbuf + 4
        lda held
        sta cbuf + 5
        lda held + 1
        sta cbuf + 6
        lda $DC00                       ; port 2, active low
        eor #$FF
        and #$1F
        sta cbuf + 7
        lda sum_step
        sta cbuf + 8
        lda sum_step + 1
        sta cbuf + 9
        lda sum_val
        sta cbuf + 10
        lda sum_val + 1
        sta cbuf + 11
        lda #3 + 8
send_cbuf:                              ; WRITE_SOCKET of cbuf + 4 on; A = command length
        sta cbuf
        lda #NET_T
        sta cbuf + 1
        lda #N_WRITE
        sta cbuf + 2
        lda handle
        sta cbuf + 3
        lda #0
        sta nf_send
        lda #NS_WRITE
        sta ns
        ldx #<cbuf
        ldy #>cbuf
        jmp uci_issue

; --- a datagram from the relay ---------------------------------------------------
on_read:
        lda rlen                        ; the reply: count (2 bytes), then the datagram
        cmp #3
        bcc @out
        lda rbuf + 1
        bne @out                        ; $FFFF: nothing came
        lda rbuf
        beq @out
        lda rbuf + 2
        cmp #'T'
        bne :+
        jmp on_steps
:       cmp #'S'
        bne :+
        jmp on_start
:       cmp #'L'
        bne :+
        jmp on_lobby
:       cmp #'W'
        bne :+
        lda started
        bne @out
        ldx #<m_joined
        ldy #>m_joined
        jsr net_msg
        lda rbuf + 4
        clc
        adc #$31
        sta $0400 + 40 + 2 + 17
        rts
:       cmp #'D'
        bne :+
        ldx #8                          ; at column 17, out of the score line's way
@d:     lda m_desync,x
        sta $0400 + 40 + 17,x
        dex
        bpl @d
        lda rbuf + 4
        ldx #17 + 10
        jsr hex_at
        lda rbuf + 3
        jmp hex_at
:       cmp #'R'
        bne :+
        ldx #<m_refused
        ldy #>m_refused
        jmp net_fail
:       cmp #'E'
        bne @out
        ldx #<m_ended
        ldy #>m_ended
        jmp net_fail
@out:   rts

on_lobby:
        lda started
        bne @out
        ldx #<m_wait
        ldy #>m_wait
        jsr net_msg
        lda rbuf + 3                    ; players present: count the bits
        ldx #$30
:       lsr
        bcc :+
        inx
:       bne :--
        stx $0400 + 40 + 2 + 21
        lda rbuf + 4
        ora #$30
        sta $0400 + 40 + 2 + 26
@out:   rts

on_start:
        lda started
        bne @out
        jsr game_clear
        lda rbuf + 3                    ; the seed's low 16 bits (never 0)
        sta rng
        lda rbuf + 4
        sta rng + 1
        ora rng
        bne :+
        inc rng
:       lda rbuf + 7
        sta present
        lda rbuf + 9
        sta delay
        lda rbuf + 10
        and #PLAYERS - 1
        sta me
        lda #0
        sta bots
        sta played
        sta played + 1
        sta held
        sta held + 1
        sta playing
        sta sumc
        lda #$FF
        sta sum_step
        sta sum_step + 1
        jsr new_round
        lda #1
        sta started
        lda #2                          ; an INPUT at once (the relay resends START until one comes)
        sta nf_send
        ldx #<m_go
        ldy #>m_go
        jsr net_msg
        jsr hud
@out:   rts

; STEPS: first (2), count, players (4), then 4 bytes a step
on_steps:
        lda started
        bne :+
        rts
:       lda rbuf + 6
        cmp #PLAYERS
        beq :+
        rts
:
        lda rbuf + 3
        sta tx
        lda rbuf + 4
        sta tx + 1
        lda rbuf + 5
        sta t2                          ; steps left in the packet
        beq @out
        ldx #7                          ; X: the row in rbuf
@row:   sec                             ; held ahead of played by less than RING?
        lda tx
        sbc played
        sta t0
        lda tx + 1
        sbc played + 1
        bne @skip
        lda t0
        cmp #RING
        bcs @skip
        lda tx
        and #RING - 1
        tay
        lda tx
        sta tag,y
        tya
        asl
        asl
        tay
        lda rbuf,x
        sta ring,y
        lda rbuf + 1,x
        sta ring + 1,y
        lda rbuf + 2,x
        sta ring + 2,y
        lda rbuf + 3,x
        sta ring + 3,y
@skip:  txa
        clc
        adc #4
        tax
        inc tx
        bne :+
        inc tx + 1
:       dec t2
        beq :+
        jmp @row
:       lda held                        ; held: the first step not in the ring
        and #RING - 1
        tay
        lda tag,y
        cmp held
        bne @out
        sec
        lda held
        sbc played
        cmp #RING
        bcs @out
        inc held
        bne :-
        inc held + 1
        jmp :-
@out:   rts

; --- the command interface -------------------------------------------------------
uci_issue:                              ; Y:X = command (length, bytes): send it, start it
        stx sp
        sty sp + 1
        ldy #0
        lda (sp),y
        sta t3
:       iny
        lda (sp),y
        sta UCI_CMD
        cpy t3
        bne :-
        lda #CT_PUSH
        sta UCI_CTRL
        rts

uci_ready:                              ; carry set when the command has finished
        lda UCI_CTRL
        tax
        and #ST_STATE
        cmp #$10
        beq :+
        txa
        and #ST_BUSY
        bne :+
        sec
        rts
:       clc
        rts

uci_collect:                            ; the reply (up to 255 bytes) -> rbuf, rlen; status -> sbuf
        lda UCI_CTRL
        and #ST_ERR
        beq :+
        lda #CT_CLRERR
        sta UCI_CTRL
:       ldx #0
@data:  lda UCI_CTRL
        and #ST_DATA_AV
        beq @stat
        lda UCI_RESP
        cpx #255
        beq @data
        sta rbuf,x
        inx
        bne @data
@stat:  stx rlen
        ldx #0
@st:    lda UCI_CTRL
        and #ST_STAT_AV
        beq @end
        lda UCI_STAT
        cpx #15
        bcs @st
        sta sbuf,x
        inx
        bne @st
@end:   lda #0
        sta sbuf,x
        lda UCI_CTRL                    ; acknowledge (the replies here are one block)
        and #ST_STATE
        beq @idle
        lda #CT_DACC
        sta UCI_CTRL
:       lda UCI_CTRL
        and #ST_DACC
        bne :-
@idle:  rts

NET_T   = $03
N_UDP   = $08
N_READ  = $10
N_WRITE = $11
.endif

.if .defined(REPLAY)
; ===========================================================================
; REPLAY builds: the steps of a relay session (build.py packs the .replay
; file and one player's checksums from the .log into REPLAY), played as
; fast as the C64 can, the checksums compared as they come. Row 1 then says
; "REPLAY OK" or the first step whose checksum differs.
; Data at REPLAY_RAM: seed (2), players, steps (2), sums (2), then 4 bytes
; a step, then step (2) and checksum (2) for each sum.
; ===========================================================================
REPLAY_RAM = $8800
.assert bss_end <= REPLAY_RAM, lderror, "the variables reach the replay"

replay_init:
        XRAM_TO_C64 REPLAY_DATA, REPLAY_RAM, REPLAY_DATA_LEN
        jsr game_clear
        lda REPLAY_RAM
        sta rng
        lda REPLAY_RAM + 1
        sta rng + 1
        ora rng
        bne :+
        inc rng
:       lda REPLAY_RAM + 2
        sta present
        lda #0
        sta bots
        sta played
        sta played + 1
        sta sumc
        sta r_ok
        sta r_ok + 1
        sta r_bad
        lda #<(REPLAY_RAM + 7)
        sta r_row
        lda #>(REPLAY_RAM + 7)
        sta r_row + 1
        lda REPLAY_RAM + 3              ; sums after the rows
        sta t0
        lda REPLAY_RAM + 4
        asl t0
        rol
        asl t0
        rol
        sta t1
        clc
        lda t0
        adc #<(REPLAY_RAM + 7)
        sta r_sum
        lda t1
        adc #>(REPLAY_RAM + 7)
        sta r_sum + 1
        lda REPLAY_RAM + 5
        sta r_left
        lda REPLAY_RAM + 6
        sta r_left + 1
        jmp new_round

replay_frame:
        lda played
        cmp REPLAY_RAM + 3
        bne @step
        lda played + 1
        cmp REPLAY_RAM + 4
        bne @step
        jmp replay_result
@step:  ldy #3
:       lda (r_row),y
        sta in,y
        dey
        bpl :-
        clc
        lda r_row
        adc #4
        sta r_row
        bcc :+
        inc r_row + 1
:       jsr game_step
        lda sumc
        bne @next
        jsr state_sum                   ; after a step 0 mod 25: the next expected one?
@cmp:   lda r_left
        ora r_left + 1
        beq @next
        ldy #1                          ; an entry for an earlier step: past it
        lda (r_sum),y
        cmp played + 1
        bcc @adv
        bne @next
        dey
        lda (r_sum),y
        cmp played
        bcc @adv
        bne @next
        ldy #2
        lda (r_sum),y
        cmp t0
        bne @bad
        iny
        lda (r_sum),y
        cmp t1
        bne @bad
        inc r_ok
        bne @fwd
        inc r_ok + 1
        jmp @fwd
@bad:   lda r_bad
        bne @fwd
        lda #1
        sta r_bad
        lda played
        sta r_badstep
        lda played + 1
        sta r_badstep + 1
@fwd:   jsr r_next
        jmp @next
@adv:   jsr r_next                      ; skip it, look at the next
        jmp @cmp
@next:  inc played
        bne :+
        inc played + 1
:       inc sumc
        lda sumc
        cmp #25
        bcc :+
        lda #0
        sta sumc
:       jmp hud

r_next: clc
        lda r_sum
        adc #4
        sta r_sum
        bcc :+
        inc r_sum + 1
:       lda r_left
        bne :+
        dec r_left + 1
:       dec r_left
        rts

replay_result:
        lda r_bad
        bne @diff
        ldx #<m_rok
        ldy #>m_rok
        jsr net_msg
        lda r_ok + 1                    ; "REPLAY OK, SUMS xxxx"
        ldx #2 + 16
        jsr hex_at
        lda r_ok
        jmp hex_at
@diff:  ldx #<m_rdiff
        ldy #>m_rdiff
        jsr net_msg
        lda r_badstep + 1
        ldx #2 + 17
        jsr hex_at
        lda r_badstep
        jmp hex_at

net_msg:                                ; as in NET builds
        stx sp
        sty sp + 1
        ldy #0
:       lda (sp),y
        beq :+
        sta $0400 + 40 + 2,y
        iny
        bne :-
:       rts
.endif

dp_at:  clc                             ; dp = sprtab + A
        adc #<sprtab
        sta dp
        lda #>sprtab
        adc #0
        sta dp + 1
        rts

; --- the score line ------------------------------------------------------------
; row 0: "1 00   2 00   3 00   4 00          3:00", in the players' colours;
; row 1: "PLAYER n WINS" when a round is over, and the frame rate
hud:    ldx #PLAYERS - 1
@p:     lda hud_col,x                   ; column
        tay
        txa
        clc
        adc #$31                        ; "1"-"4"
        sta $0400,y
        lda s_score,x
        jsr dec2                        ; A = tens, t0 = ones (screen codes)
        sta $0402,y
        lda t0
        sta $0403,y
        lda pl_col,x
        sta $D800,y
        sta $D802,y
        sta $D803,y
        dex
        bpl @p
        lda t_min
        ora #$30
        sta $0400 + 35
        lda #$3A                        ; ":"
        sta $0400 + 36
        lda t_sec
        lsr
        lsr
        lsr
        lsr
        ora #$30
        sta $0400 + 37
        lda t_sec
        and #15
        ora #$30
        sta $0400 + 38
        ; row 1: the winner, while a round is over
        lda over
        beq @clear
        jsr winner                      ; Y = the winning slot
        ldx #13
:       lda wins_text,x
        sta $0400 + 40 + 2,x
        lda pl_col,y
        sta $D800 + 40 + 2,x
        dex
        bpl :-
        tya
        clc
        adc #$31
        sta $0400 + 40 + 2 + 7
        rts
@clear: ldx #13
        lda #$20
:       sta $0400 + 40 + 2,x
        dex
        bpl :-
.ifdef AUTOPLAY
        lda step                        ; at CHECK_STEP: "SUM xxxx" at column 18
        cmp #<CHECK_STEP
        bne @nosum
        lda step + 1
        cmp #>CHECK_STEP
        bne @nosum
        jsr state_sum
        ldx #3
:       lda sum_text,x
        sta $0400 + 40 + 18,x
        dex
        bpl :-
        lda t1
        ldx #22
        jsr hex_at
        lda t0
        ldx #24
        jsr hex_at
@nosum:
.endif
        rts

CHECK_STEP = 1500
hex_at: pha                             ; A as two hex digits at row 1, column X
        lsr
        lsr
        lsr
        lsr
        jsr :+
        pla
        and #15
:       cmp #10
        bcc :+
        sbc #9                          ; (carry set) A-F are screen codes 1-6
        bne :++
:       ora #$30
:       sta $0400 + 40,x
        inx
        rts
sum_text: .byte $13, $15, $0D, $20      ; "SUM "

winner:                                 ; Y = slot with the most kills (the lowest on a tie); t3 = Y
        ldy #0
        ldx #1
:       lda s_score,x
        cmp s_score,y
        bcc :+
        beq :+
        txa
        tay
:       inx
        cpx #PLAYERS
        bne :--
        sty t3
        rts

dec2:                                   ; A (0-99) -> A = tens, t0 = ones, as screen codes; keeps X, Y
        sta t0
        lda #$30
        sta t1
:       lda t0
        cmp #10
        bcc :+
        sbc #10
        sta t0
        inc t1
        bne :-
:       ora #$30
        sta t0
        lda t1
        rts

.rodata
.include "tables.inc"
bit_of:     .byte 1, 2, 4, 8
irq_ctrl:   .byte 0, GAME_CTRL, GAME_CTRL   ; set at lines 47, HUD_LINES, 251
irq_next:   .byte HUD_LINES, 251, 47
wander_dirs: .byte 1, 9, 8, 10, 2, 6, 4, 5
hud_col:    .byte 1, 8, 15, 22
pl_col:     .byte 3, 7, 10, 13          ; cyan, yellow, light red, light green
wins_text:  .byte $10, $0C, $01, $19, $05, $12, $20, $31, $20, $17, $09, $0E, $13, $21   ; "PLAYER 1 WINS!"
.if .defined(NET)
.macro SC text                          ; upper-case text as screen codes, 0-ended
        .repeat .strlen(text), i
        .if .strat(text, i) >= 'A' && .strat(text, i) <= 'Z'
        .byte .strat(text, i) - 'A' + 1
        .else
        .byte .strat(text, i)
        .endif
        .endrepeat
        .byte 0
.endmacro
c_ident:    .byte 2, NET_T, $01
c_open:     .byte c_open_end - c_open - 1, NET_T, N_UDP, <RELAY_PORT, >RELAY_PORT
            .byte RELAY_HOST, 0
c_open_end:
hello:      .byte "H", 1, "C64", 0, 0, 0, 0, 0
m_nouci:    SC "TURN ON THE COMMAND INTERFACE"
m_nonet:    SC "NO NETWORK:"
m_join:     SC "JOINING THE RELAY"
m_joined:   SC "JOINED AS PLAYER  "
m_wait:     SC "WAITING FOR PLAYERS:   OF  "
m_go:       SC "GO!"
m_desync:   SC "DESYNC AT"
m_refused:  SC "THE RELAY SAID NO"
m_ended:    SC "THE RELAY ENDED THE GAME"
.endif
.if .defined(REPLAY)
.macro SC text
        .repeat .strlen(text), i
        .if .strat(text, i) >= 'A' && .strat(text, i) <= 'Z'
        .byte .strat(text, i) - 'A' + 1
        .else
        .byte .strat(text, i)
        .endif
        .endrepeat
        .byte 0
.endmacro
m_rok:      SC "REPLAY OK, SUMS"
m_rdiff:    SC "REPLAY DIFFERS AT "
.endif

.bss
; --- the game state: a step changes nothing outside this block ---------------
state_start:
s_xl:     .res PLAYERS
s_xh:     .res PLAYERS
s_yl:     .res PLAYERS
s_yh:     .res PLAYERS
s_vxl:    .res PLAYERS
s_vxh:    .res PLAYERS
s_vyl:    .res PLAYERS
s_vyh:    .res PLAYERS
s_head:   .res PLAYERS
s_turn:   .res PLAYERS          ; steps till the next turn while held
s_dead:   .res PLAYERS
s_inv:    .res PLAYERS
s_cool:   .res PLAYERS
s_score:  .res PLAYERS
bot_wait: .res PLAYERS
bot_dir:  .res PLAYERS
in:       .res PLAYERS
b_xl:     .res NB
b_xh:     .res NB
b_yl:     .res NB
b_yh:     .res NB
b_vxl:    .res NB
b_vxh:    .res NB
b_vyl:    .res NB
b_vyh:    .res NB
b_life:   .res NB
rng:      .res 2
step:     .res 2
present:  .res 1
bots:     .res 1
t_frac:   .res 1
t_sec:    .res 1                        ; BCD
t_min:    .res 1
over:     .res 1
state_end:
bb_x:     .res 3                ; body_blocked's points
bb_y:     .res 3
bb_i:     .res 1

; --- the display's own -------------------------------------------------------
p_xl:     .res PLAYERS                  ; where the ships were before the step
p_xh:     .res PLAYERS
p_yl:     .res PLAYERS
p_yh:     .res PLAYERS
cam_x:    .res 2
cam_y:    .res 2
half:     .res 1
me:       .res 1                        ; this machine's slot (the camera's ship)
.if .defined(NET)
handle:   .res 1                        ; the UDP socket
ns:       .res 1                        ; the command running: NS_*
netdead:  .res 1
started:  .res 1
playing:  .res 1
delay:    .res 1
nf_send:  .res 1                        ; frames since the last WRITE
nf_step:  .res 1                        ; frames since the last step
played:   .res 2                        ; steps played
held:     .res 2                        ; the first step not in the ring
sumc:     .res 1                        ; steps since a checksum, 0-24
sum_step: .res 2
sum_val:  .res 2
rlen:     .res 1
tag:      .res RING                     ; low byte of the step in each ring slot
ring:     .res RING * 4
rbuf:     .res 256
sbuf:     .res 16
cbuf:     .res 32
.endif
.if .defined(REPLAY)
played:   .res 2
sumc:     .res 1
r_ok:     .res 2
r_bad:    .res 1
r_badstep: .res 2
r_left:   .res 2
.endif
bss_end:
frame:    .res 1
newframe: .res 1
irq_n:    .res 1
sprtab:   .res 512                      ; built here, DMA'd to $20400 at line 251
