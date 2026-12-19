; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; arena_core.inc - the arena's game, shared by its two displays: arena.s
; (VIC-X) and arena64.s (a stock C64's VIC-II). Everything that decides the
; game is here: the state, the step, the bots, the checksum, the network
; (NET builds), the replay (REPLAY builds) and the score line, so the two
; versions play the same game and agree on every checksum in one session.
;
; The display file defines, before it includes this:
;   SOLID_RAM  a 4 KB-aligned page for the 64x64 solid map (filled by it)
;   HUD_SCR    the text screen whose rows 0-1 are the score line
; and, for REPLAY builds, REPLAY_RAM and the macro REPLAY_LOAD (the replay
; data to REPLAY_RAM). It provides cpu_end-style frame code itself; the
; core never touches video hardware beyond HUD_SCR and colour RAM rows 0-1.
;
; MENU builds (arena_menu.inc, M6) add the menus, practice and ARENA.CFG;
; they are NET builds too. The display then also provides panel_on and
; panel_off, calls menu_start instead of starting a game, frame_logic each
; frame, and pan_cam for the camera while mode is MODE_MENU; it defines
; PANEL_CRAM when the panel's colours are its own (not the playfield's).

.if .defined(MENU) .and .not .defined(NET)
NET = 1
.endif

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
.ifndef ROUND_MIN                       ; (a build may set it: ROUND_MIN=1 for tests)
ROUND_MIN  = 3                      ; minutes
.endif
OVER_STEPS = 125                    ; the "wins" message before a new round
HIT_R      = 768                    ; bullet hits a ship within 12 px (1/64 px units)
.assert (2 * HIT_R) .mod 256 = 0, error, "HIT_R: the test compares high bytes"
BODY_R     = 576                    ; a ship's corners, 9 px from its centre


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
        bne :+
        jmp @no
:       lda s_dead,y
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
        lda s_deaths,y                  ; (RESULT reports deaths too)
        clc
        adc #1
        sta s_deaths,y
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
        bmi :+
        jmp @ship
:       rts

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

.if .defined(NET)
; ===========================================================================
; The network (NET builds): the relay's protocol (notes/arena.md 1.6) over
; the Ultimate Command Interface's network target, one UDP socket. A command
; runs while the C64 draws: net_poll starts one, a later frame collects its
; reply (a READ with nothing there takes 40 ms). It alternates: an INPUT
; (HELLO before the game) every second frame, a READ otherwise.
; ===========================================================================
.ifndef UCI_CTRL                         ; (the VIC-X build has them from kit.inc)
UCI_CTRL   = $DF1C
UCI_CMD    = $DF1D
UCI_RESP   = $DF1E
UCI_STAT   = $DF1F
.endif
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
NAME_LEN   = 8
RES_KEPT   = 1                          ; the round is over: its RESULT goes out
RES_SHOWN  = 2                          ; END came: the results show
RESULTS_FRAMES = 250                    ; for 5 s (PAL), then a new lobby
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
.if .defined(MENU)
        rts
.else
        ldx #<m_join
        ldy #>m_join
        jmp net_msg
.endif
@fail:  ldx #<m_nonet
        ldy #>m_nonet
        jsr net_msg
        ldx #0                          ; and the status after it
:       lda sbuf,x
        beq :+
        jsr petscii_sc
        sta HUD_SCR + 40 + 14,x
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
        sta HUD_SCR + 40 + 2,y
        iny
        bne :-
:       lda #$20
:       cpy #30
        bcs :+
        sta HUD_SCR + 40 + 2,y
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
        lda res_state                   ; after END: the results, then a new lobby
        cmp #RES_SHOWN
        bne :+
        inc res_frames
        lda res_frames
        cmp #RESULTS_FRAMES
        bcc @out
        jmp net_newgame
:       lda started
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
        lda res_state                   ; the round just ended: keep its result
        bne :+
        lda over
        beq :+
        jsr keep_result
:       inc played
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
        bcs :+
        rts
:       jsr uci_collect
        lda ns
        cmp #NS_READ
        bne :+
        jsr on_read
:       lda #NS_IDLE
        sta ns
@issue:
.if .defined(MENU)
        lda mode                        ; not in a match: the menu's questions only
        cmp #MODE_NET
        beq @match
        lda ask_want
        beq @out
        lda nf_send
        cmp #25
        bcc @read
        jmp send_ask
@match: lda leaving                     ; RUN/STOP: BYE, then the menu
        beq :+
        jmp send_bye
:
.endif
        lda res_state
        cmp #RES_SHOWN
        beq @read                       ; the results: nothing to say
        lda started
        bne @input
        lda nf_send                     ; before the game: HELLO twice a second
        cmp #25
        bcc @read
        jmp send_hello
@input: lda nf_send
        cmp #2
        bcc @read
        lda res_state                   ; the round over: RESULT and INPUT in turn
        beq :+
        lda res_tog
        eor #1
        sta res_tog
        beq :+
        jmp send_result
:       jmp send_input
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
        cpx #HELLO_LEN
        bne :-
        lda #3 + HELLO_LEN
        jmp send_cbuf

send_result:                            ; F: step (2), winner, kills (4), deaths (4)
        lda #'F'
        sta cbuf + 4
        ldx #0
:       lda res_step,x
        sta cbuf + 5,x
        inx
        cpx #11
        bne :-
        lda #3 + 12
        jmp send_cbuf

; keep_result: the round has just ended (over set): its step, winner, kills
keep_result:
        lda step
        sta res_step
        lda step + 1
        sta res_step + 1
        jsr winner
        sty res_win
        ldx #PLAYERS - 1
:       lda s_score,x
        sta res_kills,x
        lda s_deaths,x
        sta res_deaths,x
        dex
        bpl :-
        lda #RES_KEPT
        sta res_state
        rts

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

; take_cookie: a CHALLENGE's cookie (rbuf + 3 on) into hello_cookie, the one
; store HELLO, REGISTER and QUERY send (protocol 4, the address check). Only
; a whole one ("C" and 8 bytes): carry set and nothing taken for any other.
take_cookie:
        lda rbuf                        ; the datagram's length (on_read: rbuf + 1 is 0)
        cmp #1 + 8
        bne @no
        lda rlen                        ; and all of it read
        cmp #2 + 1 + 8
        bcc @no
        ldx #7
:       lda rbuf + 3,x
        sta hello_cookie,x
        dex
        bpl :-
        clc
        rts
@no:    sec
        rts

; --- a datagram from the relay ---------------------------------------------------
on_read:
        lda rlen                        ; the reply: count (2 bytes), then the datagram
        cmp #3
        bcc @out
        lda rbuf + 1
        bne @out                        ; $FFFF: nothing came
        lda rbuf
        beq @out
.if .defined(MENU)
        lda mode
        cmp #MODE_NET
        beq :+
        jmp menu_read
:
.endif
        lda rbuf + 2
        cmp #'C'                        ; CHALLENGE: the address check. The cookie only:
        bne :+                          ; the next HELLO (twice a second) carries it, so
        jmp take_cookie                 ; a stream of Cs cannot make it send faster
:       cmp #'T'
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
        rts                             ; (the LOBBY that follows says more; a
                                        ; WELCOME answers every HELLO)
:       cmp #'D'
        bne :+
        ldx #8                          ; at column 17, out of the score line's way
@d:     lda m_desync,x
        sta HUD_SCR + 40 + 17,x
        dex
        bpl @d
        lda rbuf + 4
        ldx #17 + 10
        jsr hex_at
        lda rbuf + 3
        jmp hex_at
:       cmp #'R'
        bne @notr
        ldx #<m_refused
        ldy #>m_refused
        lda rbuf + 3
        cmp #2                          ; 2: the version (the relay wants a newer one)
        bne :+
        ldx #<m_update
        ldy #>m_update
:       cmp #5                          ; 5: the name is someone else's
        bne :+
        ldx #<m_taken
        ldy #>m_taken
:
.if .defined(MENU)
        jmp net_refused                 ; back to the menu, the reason on row 1
.else
        jmp net_fail
.endif
@notr:  cmp #'E'
        bne @out
        jmp on_end
@out:   rts

on_lobby:                               ; GROUP (4), state, seconds, mask, NAMES
        lda started
        ora res_state
        bne @out
        lda #<(rbuf + 10)
        sta sp
        lda #>(rbuf + 10)
        sta sp + 1
        lda #0                          ; (no kills in a lobby)
        sta t2
        jsr show_names
        lda rbuf + 7
        bne @count
        ldx #<m_wait
        ldy #>m_wait
        jsr net_msg
        jmp @group
@count: ldx #<m_count
        ldy #>m_count
        jsr net_msg
        lda rbuf + 8                    ; a beep each second (arena_sfx.inc)
        cmp sf_sec
        beq :+
        sta sf_sec
        inc sf_beep
:       lda rbuf + 8
        jsr dec2
        sta HUD_SCR + 40 + 2 + 12
        lda t0
        sta HUD_SCR + 40 + 2 + 13
@group: lda rbuf + 3                    ; PUBLIC, or the group's code
        bne :+
        ldx #5
@p:     lda m_public,x
        sta HUD_SCR + 40 + 24,x
        dex
        bpl @p
        rts
:       ldx #3
@g:     lda rbuf + 3,x
        jsr petscii_sc
        sta HUD_SCR + 40 + 24,x
        dex
        bpl @g
@out:   rts

; show_names: row 0 as four columns of 10, the NAMES at (sp) in the players'
; colours; then, when t2 (on entry) is not 0, each name's kills from
; res_kills in the column's last two places
show_names:
        lda t2
        sta sn_kills
        lda #0
        sta t2                          ; the slot
@slot:  ldx t2
        lda col10,x
        sta t1                          ; the screen column
        txa
        asl
        asl
        asl
        sta t0                          ; the name's first byte
        lda #0
        sta t3                          ; places done
@ch:    lda t3
        cmp #NAME_LEN
        bcs @pad
        ldy t0
        lda (sp),y
        beq @pad
        jsr petscii_sc
        jmp @put
@pad:   lda #$20
@put:   ldy t1
        sta HUD_SCR,y
        ldx t2
        lda pl_col,x
        sta $D800,y
        inc t0
        inc t1
        inc t3
        lda t3
        cmp #10
        bcc @ch
        lda sn_kills                    ; the kills, for a named slot
        beq @next
        lda t2                          ; a NAME's first byte: slot * 8
        asl
        asl
        asl
        tay
        lda (sp),y
        beq @next
        ldx t2
        ldy t1                          ; (dec2 uses t1; it keeps Y)
        lda res_kills,x
        jsr dec2
        sta HUD_SCR - 2,y
        lda t0
        sta HUD_SCR - 1,y
@next:  inc t2
        lda t2
        cmp #PLAYERS
        bcc @slot
        rts

; on_end: END: the results for RESULTS_FRAMES, then net_newgame
on_end:
        lda started
        beq @out
        lda res_state
        cmp #RES_SHOWN
        beq @out
        cmp #RES_KEPT
        beq :+
        jsr keep_result                 ; (ended before the round did)
:       lda #RES_SHOWN
        sta res_state
        lda #0
        sta res_frames
        lda #<names
        sta sp
        lda #>names
        sta sp + 1
        lda #1
        sta t2
        jsr show_names
        lda rbuf + 3                    ; round over: who won; else why it ended
        cmp #2
        beq :+
        ldx #<m_ended
        ldy #>m_ended
        jmp net_msg
:       ldx #<m_draw
        ldy #>m_draw
        lda res_win                     ; $FF: a draw
        bmi @msg
        ldx #<m_wins
        ldy #>m_wins
        jsr net_msg
        lda res_win                     ; the winner's name in front of " WINS!"
        asl
        asl
        asl
        tay
        ldx #0
:       lda names,y
        beq :+
        jsr petscii_sc
        sta HUD_SCR + 40 + 2,x
        iny
        inx
        cpx #NAME_LEN
        bne :-
:       ldy #0                          ; then " WINS!" after it
:       lda m_wins,y
        beq @out
        sta HUD_SCR + 40 + 2,x
        inx
        iny
        bne :-
@out:   rts
@msg:   jmp net_msg

; net_newgame: after a game, ready for the next lobby: the game and the
; network's game variables from zero (the socket and a command in flight
; stay), then a HELLO at once
net_newgame:
        jsr net_reset
        jsr game_clear
        lda #$FF
        sta sum_step
        sta sum_step + 1
        lda #25                         ; a HELLO at once
        sta nf_send
        ldx #<m_join
        ldy #>m_join
        jmp net_msg

; net_reset: no match, no lobby: the game's network variables from zero
net_reset:
        ldx #rlen - started
        lda #0
:       sta started,x
        dex
        bpl :-
        ldx #res_end - res_state - 1
:       sta res_state,x
        dex
        bpl :-
        ldx #RING - 1                   ; no step held
:       txa
        eor #$80
        sta tag,x
        dex
        bpl :-
        rts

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
        ldx #NAME_LEN * PLAYERS - 1     ; the players' names, for the results
:       lda rbuf + 11,x
        sta names,x
        dex
        bpl :-
        ldx #34                         ; the lobby's names off the score line
        lda #$20
:       sta HUD_SCR,x
        dex
        bpl :-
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

replay_init:
        REPLAY_LOAD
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
        sta HUD_SCR + 40 + 2,y
        iny
        bne :-
:       rts
.endif

; --- helpers both displays use ---------------------------------------------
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

; --- the opponent arrows -------------------------------------------------------
; arrows: for each other ship in play that is off the screen but within a
; screen of its edge, an arrow at the edge toward it: arr_d,x = its
; direction (0 up, then clockwise in 45 degree steps; $FF: none), arr_xl/h,
; arr_y = its centre in the camera's pixels (as a sprite's dx, dy). The
; display draws them in the players' colours. The view is 320x184 around
; (CAM_DX, CAM_DY) in both displays. Only reads the state.
ARW_HW = 160                            ; half the view
ARW_HH = 92
arrows:
        ldx #PLAYERS - 1
        lda #$FF
:       sta arr_d,x
        dex
        bpl :-
.if .defined(MENU)
        lda mode                        ; not over the menu
        bne :+
        rts
:
.endif
        ldx #PLAYERS - 1
@p:     stx cur
        cpx me
        beq @skip
        lda present
        and bit_of,x
        beq @skip
        lda s_dead,x
        beq :+
@skip:  jmp @next
:       jsr ship_px
        sec                             ; dx = tx - cam_x - CAM_DX, 10 bits signed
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
        bcs @next
        sta arr_cx
        lda t0
        sta arr_ax
        lda t1
        sta arr_ax + 1
        sec                             ; dy, the same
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
        bcs @next
        tay                             ; A = the y code
        ora arr_cx
        beq @next                       ; on the screen
        ldx cur
        clc
        lda #CAM_DY
        adc t0
        sta arr_y,x
        clc
        lda #<CAM_DX
        adc arr_ax
        sta arr_xl,x
        lda #>CAM_DX
        adc arr_ax + 1
        sta arr_xh,x
        iny                             ; (cy + 1) * 3 + cx + 1
        sty t2
        tya
        asl
        adc t2
        sec
        adc arr_cx
        tay
        lda arw_dir,y
        sta arr_d,x
@next:  ldx cur
        dex
        bmi :+
        jmp @p
:       rts

sext10:                                 ; A = bits 8-9 -> t1, sign-extended
        and #3
        cmp #2
        bcc :+
        ora #$FC
:       sta t1
        rts

; arw_axis: t1:t0 = signed distance on axis Y (0 x, 1 y) from the view's
; centre. Carry set: more than a screen beyond the edge. Else A = 0 when on
; the screen on this axis, 1 or $FF past its far or near edge, and t1:t0 =
; the arrow's place on this axis (inside the edge by its margin)
arw_axis:
        lda #0
        sta t2                          ; the sign
        lda t1
        bpl :+
        dec t2
        sec
        lda #0
        sbc t0
        sta t0
        lda #0
        sbc t1
        sta t1
:       lda t0                          ; |v| >= range: too far
        cmp arw_rl,y
        lda t1
        sbc arw_rh,y
        bcs @out
        lda #0
        sta t3
        lda t1
        bne @past
        lda t0
        cmp arw_half,y
        bcc @on
@past:  lda #1                          ; off the screen on this axis
        sta t3
        lda arw_lim,y
        bne @set
@on:    cmp arw_lim,y                   ; on it: the arrow no further than the margin
        bcc @set
        lda arw_lim,y
@set:   sta t0
        lda #0
        sta t1
        bit t2
        bpl :+
        sec                             ; negative again
        lda #0
        sbc t0
        sta t0
        lda #0
        sbc #0
        sta t1
        lda t3                          ; and the code
        beq :+
        lda #$FF
        sta t3
:       lda t3
        clc
        rts
@out:   rts

; --- the score line ------------------------------------------------------------
; row 0: "1 00   2 00   3 00   4 00          3:00", in the players' colours;
; row 1: "PLAYER n WINS" when a round is over, and the frame rate
hud:    ldx #PLAYERS - 1
@p:     lda hud_col,x                   ; column
        tay
        txa
        clc
        adc #$31                        ; "1"-"4"
        sta HUD_SCR,y
        lda s_score,x
        jsr dec2                        ; A = tens, t0 = ones (screen codes)
        sta HUD_SCR + 2,y
        lda t0
        sta HUD_SCR + 3,y
        lda pl_col,x
        sta $D800,y
        sta $D802,y
        sta $D803,y
        dex
        bpl @p
        lda t_min
        ora #$30
        sta HUD_SCR + 35
        lda #$3A                        ; ":"
        sta HUD_SCR + 36
        lda t_sec
        lsr
        lsr
        lsr
        lsr
        ora #$30
        sta HUD_SCR + 37
        lda t_sec
        and #15
        ora #$30
        sta HUD_SCR + 38
        ; row 1: the winner, while a round is over
        lda over
        beq @clear
        jsr winner                      ; Y = the winning slot, $FF a draw
        iny
        bne @won
        ldx #13
:       lda draw_text,x
        sta HUD_SCR + 40 + 2,x
        dex
        bpl :-
        rts
@won:   dey
        ldx #13
:       lda wins_text,x
        sta HUD_SCR + 40 + 2,x
        lda pl_col,y
        sta $D800 + 40 + 2,x
        dex
        bpl :-
        tya
        clc
        adc #$31
        sta HUD_SCR + 40 + 2 + 7
        rts
@clear: ldx #13
        lda #$20
:       sta HUD_SCR + 40 + 2,x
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
        sta HUD_SCR + 40 + 18,x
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
:       sta HUD_SCR + 40,x
        inx
        rts
sum_text: .byte $13, $15, $0D, $20      ; "SUM "

winner:                                 ; Y = slot with the most kills, $FF when two or more share
        ldy #0                          ; the most (a draw); t3 = Y
        sty t3                          ; t3 = 1 while the best so far is shared
        ldx #1
@next:  lda s_score,x
        cmp s_score,y
        bcc @lower
        bne @more
        lda #1
        sta t3
        bne @lower
@more:  txa
        tay
        lda #0
        sta t3
@lower: inx
        cpx #PLAYERS
        bne @next
        lda t3
        beq :+
        ldy #$FF
:       sty t3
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
arw_rl:     .byte <(ARW_HW + 320), <(ARW_HH + 184)  ; more than a screen past the edge
arw_rh:     .byte >(ARW_HW + 320), >(ARW_HH + 184)
arw_half:   .byte ARW_HW, ARW_HH
arw_lim:    .byte ARW_HW - 14, ARW_HH - 12      ; the arrow's centre inside the edge
arw_dir:    .byte 7, 0, 1, 6, 0, 2, 5, 4, 3     ; by (cy + 1) * 3 + cx + 1
wander_dirs: .byte 1, 9, 8, 10, 2, 6, 4, 5
hud_col:    .byte 1, 8, 15, 22
pl_col:     .byte 3, 7, 10, 13          ; cyan, yellow, light red, light green
draw_text:  .byte $04, $12, $01, $17, $21, $20, $20, $20, $20, $20, $20, $20, $20, $20   ; "DRAW!"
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
RLY_HOST = 63                           ; a relay's host, at most (VICX.RLY)
.assert .strlen(RELAY_HOST) >= 1 .and .strlen(RELAY_HOST) <= RLY_HOST, error, "RELAY_HOST: 1-63 characters"
c_open:     .byte .strlen(RELAY_HOST) + 5, NET_T, N_UDP, <RELAY_PORT, >RELAY_PORT
c_host:     .byte RELAY_HOST, 0         ; (written: VICX.RLY's, if there is one)
            .res RLY_HOST - .strlen(RELAY_HOST), 0
.macro PADSTR text, n                   ; ASCII, padded with $00 to n bytes
.if .strlen(text) > 0
        .byte text
.endif
        .res n - .strlen(text), 0
.endmacro
hello:      .byte "H", 4, "ARNA"        ; version 4: GAME, NAME, GROUP, token, COOKIE (MENU
                                        ; builds write NAME, GROUP and token here)
            PADSTR ARENA_NAME, NAME_LEN
            PADSTR ARENA_GROUP, 4
            ARENA_TOKEN                 ; (a macro from the build: 8 bytes)
hello_cookie:
            .res 8, 0                   ; the latest CHALLENGE's cookie (REGISTER and QUERY's too)
HELLO_LEN = * - hello                   ; 34
.assert HELLO_LEN = 34, error, "HELLO is 34 bytes in protocol 4"
col10:      .byte 0, 10, 20, 30
m_count:    SC "STARTING IN"
m_public:   .byte $10, $15, $02, $0C, $09, $03   ; "PUBLIC"
m_wins:     SC " WINS!"
m_nouci:    SC "TURN ON THE COMMAND INTERFACE"
m_nonet:    SC "NO NETWORK:"
m_join:     SC "JOINING THE RELAY"
m_wait:     SC "WAITING FOR PLAYERS"
m_go:       SC "GO!"
m_desync:   SC "DESYNC AT"
m_refused:  SC "THE RELAY SAID NO"
m_taken:    SC "THE NAME IS TAKEN"
m_update:   SC "UPDATE ARENA"
m_ended:    SC "THE RELAY ENDED THE GAME"
m_draw:     SC "DRAW!"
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
s_deaths: .res PLAYERS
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
arr_d:    .res PLAYERS                  ; the opponent arrows (arrows)
arr_xl:   .res PLAYERS
arr_xh:   .res PLAYERS
arr_y:    .res PLAYERS
arr_cx:   .res 1
arr_ax:   .res 2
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
cbuf:     .res 48                       ; 4 bytes of UCI header, then the message (HELLO: 34)
names:    .res NAME_LEN * PLAYERS       ; START's NAMES
res_state: .res 1                       ; RES_*
res_tog:  .res 1
res_frames: .res 1
res_step: .res 2                        ; (send_result sends these 7 bytes in order)
res_win:  .res 1
res_kills: .res PLAYERS
res_deaths: .res PLAYERS                ; (send_result: res_step to here, 11 bytes)
sn_kills: .res 1
res_end:
.endif
.if .defined(REPLAY)
played:   .res 2
sumc:     .res 1
r_ok:     .res 2
r_bad:    .res 1
r_badstep: .res 2
r_left:   .res 2
.endif

.include "arena_sfx.inc"
.if .defined(MENU)
.include "arena_menu.inc"
.endif
