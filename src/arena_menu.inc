; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; arena_menu.inc - the menus (MENU builds, notes/arena.md 6.6): included by
; arena_core.inc, so both displays share them. A panel of text over a game
; of four bots: QUICK MATCH, JOIN A GROUP, PRACTICE, LEADERBOARD, NAME,
; INFORMATION. The panel is VIC-II text in extended background colour mode:
; its characters' backgrounds come from $D022-$D024, which are opaque on
; VIC-X (only $D021 is see-through), so the arena shows around it; the stock
; version shows it in a band of the score line's screen (arena64.s). Each
; display gives panel_on and panel_off.
;
; The name and its token live in ARENA.CFG on the disk the game came from
; (KERNAL LOAD at the start, SAVE when the relay gives a name its token). A
; name that could not be registered (no network) is kept as a guest's.
;
; Modes: MODE_MENU (the bots play, the panel takes the stick), MODE_PRACTICE
; (this C64 against three bots, no network), MODE_NET (lobby, match,
; results: the NET code as before). RUN/STOP goes back to the menu; in
; MODE_NET it says BYE to the relay first.

.if .defined(REPLAY)
.error "MENU and REPLAY do not go together"
.endif

MODE_MENU     = 0
MODE_PRACTICE = 1
MODE_NET      = 2
S_MAIN     = 0                          ; the panel's screens
S_NAME     = 1
S_GROUP    = 2
S_BOARD    = 3
S_INFO     = 4
P_TOP      = 3                          ; the panel: text rows 3-21, columns 5-34
P_H        = 19
P_LEFT     = 5
P_W        = 30
BG_PANEL   = $40                        ; ECM: background $D022
BG_FRAME   = $80                        ; $D023
BG_HI      = $C0                        ; $D024
J_UP       = 1
J_DOWN     = 2
J_LEFT     = 4
J_RIGHT    = 8
J_FIRE     = 16
N_ENTRIES  = 6
ASK_TRIES  = 10                         ; a question to the relay: 10 tries, 0.5 s apart
CFG_LEN    = NAME_LEN + 8               ; ARENA.CFG: NAME, token
cp         = zp + 17                    ; 2: colour RAM pointer (REPLAY's r_row)

K_SETMSG   = $FF90
K_SCNKEY   = $FF9F
K_SETLFS   = $FFBA
K_SETNAM   = $FFBD
K_OPEN     = $FFC0
K_CLOSE    = $FFC3
K_CHKIN    = $FFC6
K_CLRCHN   = $FFCC
K_CHRIN    = $FFCF
K_LOAD     = $FFD5
K_SAVE     = $FFD8
K_GETIN    = $FFE4

.macro SCX text                         ; as SC, lower case as upper
        .repeat .strlen(text), i
        .if .strat(text, i) >= 'A' && .strat(text, i) <= 'Z'
        .byte .strat(text, i) - 'A' + 1
        .elseif .strat(text, i) >= 'a' && .strat(text, i) <= 'z'
        .byte .strat(text, i) - 'a' + 1
        .else
        .byte .strat(text, i)
        .endif
        .endrepeat
        .byte 0
.endmacro

.macro MSG text                         ; text on row 1 (net_msg)
        ldx #<text
        ldy #>text
        jsr net_msg
.endmacro

.macro LIST list                        ; a panel list (pnl_list)
        lda #<list
        sta tx
        lda #>list
        sta tx + 1
        jsr pnl_list
.endmacro

.code
; ===========================================================================
; menu_start: once, from the display's start, before its raster interrupt
; (the KERNAL's disk routines run then)
; ===========================================================================
menu_start:
        lda #$80
        sta kprev
        lda #$7F                        ; keyboard row 7 (RUN/STOP), the idle value
        sta $DC00
        lda #0
        sta net_up
        sta msel
        lda $BA                         ; the drive the game came from
        cmp #8
        bcs :+
        lda #8
:       sta dev
        jsr cfg_load
        jsr rly_load
        ; fall through

; menu_enter: the menu, over a game of four bots
menu_enter:
        lda #MODE_MENU
        sta mode
        lda #0
        sta leaving
        sta ask_want
        sta then
        sta me
        jsr net_reset
        jsr game_clear
        lda $D012                       ; a different demo each time
        eor frame
        sta rng
        lda $DC04
        ora #1
        sta rng + 1
        lda #%1111
        sta bots
        sta present
        jsr new_round
        jsr hud_clear
        ldx #4                          ; "ARENA" at the score line's left
:       lda m_arena,x
        sta HUD_SCR + 1,x
        dex
        bpl :-
        jsr back_main
        jmp panel_on

hud_clear:                              ; rows 0-1: spaces, white
        ldx #79
:       lda #$20
        sta HUD_SCR,x
        lda #1
        sta $D800,x
        dex
        bpl :-
        rts

; pan_cam: the menu's camera drifts east over the arena (the stock version
; needs the vertical fine scroll to stay put while its band shows)
pan_cam:
        inc cam_x
        bne :+
        inc cam_x + 1
        lda cam_x + 1
        and #3
        sta cam_x + 1
:       lda #<300
        sta cam_y
        lda #>300
        sta cam_y + 1
        rts

; ===========================================================================
; frame_logic: each frame, from the display's loop
; ===========================================================================
frame_logic:
        lda mode
        cmp #MODE_NET
        bne @local
        jsr stop_edge                   ; RUN/STOP: BYE, then the menu
        bcc :+
        lda #1
        sta leaving
:       jmp net_frame
@local: lda net_up                      ; answers to the menu's questions
        beq :+
        jsr net_frame
:       lda mode
        bne @prac
        jsr menu_input
        lda frame
        and #1
        bne @out
        jmp game_step                   ; the bots, behind the panel
@prac:  jsr stop_edge
        bcc :+
        jmp menu_enter
:       lda frame
        and #1
        bne @out
        lda $DC00                       ; port 2, active low
        eor #$FF
        and #$1F
        sta in
        lda over
        sta was_over
        jsr game_step
        jsr hud
        lda was_over                    ; the round's message over: the menu
        beq @out
        lda over
        bne @out
        jmp menu_enter
@out:   rts

; stop_edge: carry set when RUN/STOP has just been pressed
stop_edge:
        ldx kprev
        lda #$7F
        sta $DC00
        lda $DC01
        and #$80
        sta kprev
        bne @no
        txa
        beq @no
        sec
        rts
@no:    clc
        rts

; ===========================================================================
; The panel
; ===========================================================================
; pnl_row: sp (and cp, the colour) at the panel's row Y; keeps X and Y
pnl_row:
        lda prow_lo,y
        sta sp
        lda prow_hi,y
        sta sp + 1
.ifdef PANEL_CRAM
        lda prow_lo,y
        sta cp
        lda prow_hi,y
        clc
        adc #>($D800 - HUD_SCR)
        sta cp + 1
.endif
        rts

; pnl_clear: the frame and an empty inside
pnl_clear:
        ldy #P_H - 1
@row:   sty t3
        jsr pnl_row
        lda #$20 | BG_PANEL
        cpy #0
        beq @fr
        cpy #P_H - 1
        bne @in
@fr:    lda #$20 | BG_FRAME
@in:    ldy #P_W - 2
:       sta (sp),y
        dey
        bne :-
        lda #$20 | BG_FRAME
        sta (sp),y
        ldy #P_W - 1
        sta (sp),y
.ifdef PANEL_CRAM
        lda #1
:       sta (cp),y
        dey
        bpl :-
.endif
        ldy t3
        dey
        bpl @row
        rts

; pnl_wipe: the panel's place back to spaces (VIC-X: see-through)
pnl_wipe:
        ldy #P_H - 1
@row:   jsr pnl_row
        sty t3
        lda #$20
        ldy #P_W - 1
:       sta (sp),y
        dey
        bpl :-
        ldy t3
        dey
        bpl @row
        rts

; pnl_bar: row Y's inside as spaces on pbg's background
pnl_bar:
        jsr pnl_row
        lda #$20
        ora pbg
        sty t3
        ldy #P_W - 2
:       sta (sp),y
        dey
        bne :-
        ldy t3
        rts

; pnl_text: the text at (tx) (screen codes, 0-ended) at row Y, column X, on
; pbg's background; tx ends past the 0
pnl_text:
        stx t2
        jsr pnl_row
        ldy #0
@c:     sty t3
        lda (tx),y
        beq @done
        ora pbg
        ldy t2
        sta (sp),y
        inc t2
        ldy t3
        iny
        bne @c
@done:  tya
        sec
        adc tx
        sta tx
        bcc :+
        inc tx + 1
:       rts

; pnl_list: (tx) = row, column, text, ... ; $FF ends
pnl_list:
        ldy #0
        lda (tx),y
        cmp #$FF
        beq @out
        pha
        iny
        lda (tx),y
        tax
        clc
        lda tx
        adc #2
        sta tx
        bcc :+
        inc tx + 1
:       pla
        tay
        jsr pnl_text
        jmp pnl_list
@out:   rts

; put_num: the last A places of numbuf at column Y of the row at sp
put_num:
        sta t2
        lda #5
        sec
        sbc t2
        tax
:       lda numbuf,x
        ora pbg
        sta (sp),y
        inx
        iny
        dec t2
        bne :-
        rts

; num5: t1:t0 -> numbuf, five places, leading zeros as spaces
num5:   lda #1
        sta lz
        ldx #0
@dig:   ldy #0
@sub:   sec
        lda t0
        sbc p10_lo,x
        sta t2
        lda t1
        sbc p10_hi,x
        bcc @got
        sta t1
        lda t2
        sta t0
        iny
        bne @sub
@got:   tya
        bne @nz
        cpx #4
        beq @nz
        lda lz
        bne @sp
@nz:    lda #0
        sta lz
        tya
        ora #$30
        bne @put
@sp:    lda #$20
@put:   sta numbuf,x
        inx
        cpx #5
        bne @dig
        rts

; name_sc: NAME (ASCII, $00-padded) at (tx) -> tbuf as screen codes, 0-ended
name_sc:
        ldy #0
:       lda (tx),y
        beq :+
        jsr petscii_sc
        sta tbuf,y
        iny
        cpy #NAME_LEN
        bne :-
:       lda #0
        sta tbuf,y
        rts

; ===========================================================================
; Input: the stick in port 2, and the keyboard while the stick is still
; ===========================================================================
; read_ctl: A = the stick's new presses (J_*; up and down repeat when held),
; kch = a key from the keyboard (PETSCII) or 0
read_ctl:
        lda #0
        sta kch
        lda $DC00
        eor #$FF
        and #$1F
        sta t0
        bne @stick
        jsr K_SCNKEY                    ; (the stick would type phantom keys)
        jsr K_GETIN
        sta kch
        lda #$7F
        sta $DC00
@stick: lda joy_prev
        eor #$FF
        and t0
        sta t1
        lda t0
        cmp joy_prev
        bne @norep
        and #J_UP | J_DOWN | J_LEFT | J_RIGHT
        beq @norep
        inc joy_rep
        lda joy_rep
        cmp #24
        bcc @keep
        lda #18
        sta joy_rep
        lda t0
        and #J_UP | J_DOWN | J_LEFT | J_RIGHT
        ora t1
        sta t1
        bne @keep
@norep: lda #0
        sta joy_rep
@keep:  lda t0
        sta joy_prev
        lda t1
        rts

; key_dir: A |= the stick bit kch stands for (cursor keys, W A S D, RETURN
; and space as fire)
key_dir:
        sta t0
        ldx #9
:       lda kch
        cmp kd_keys,x
        beq :+
        dex
        bpl :-
        lda t0
        rts
:       lda kd_bits,x
        ora t0
        rts

menu_input:
        jsr read_ctl
        ldx mscr
        cpx #S_NAME
        beq @raw
        cpx #S_GROUP
        beq @raw
        jsr key_dir
@raw:   sta prs
        ldx mscr
        lda in_lo,x
        sta t0
        lda in_hi,x
        sta t1
        lda prs
        jmp (t0)

back_main:
        lda #S_MAIN
        sta mscr
        ; fall through

; ===========================================================================
; The main screen
; ===========================================================================
draw_main:
        jsr pnl_clear
        lda #BG_PANEL
        sta pbg
        LIST main_list
        ldx #0
@e:     stx mi
        txa                             ; rows 3, 5, ... 13
        asl
        adc #3
        tay
        lda #BG_PANEL
        cpx msel
        bne :+
        lda #BG_HI
:       sta pbg
        jsr pnl_bar
        lda ent_lo,x
        sta tx
        lda ent_hi,x
        sta tx + 1
        ldx #9
        jsr pnl_text
        ldx mi
        inx
        cpx #N_ENTRIES
        bne @e
        lda #BG_PANEL
        sta pbg
        lda cfg                         ; the name, or none yet
        bne :+
        LIST noname_list
        rts
:       LIST name_list
        lda #<cfg
        sta tx
        lda #>cfg
        sta tx + 1
        jsr name_sc
        lda #<tbuf
        sta tx
        lda #>tbuf
        sta tx + 1
        ldy #15
        ldx #13
        jsr pnl_text
        ldx #NAME_LEN - 1               ; no token: a guest
        lda #0
:       ora cfg + NAME_LEN,x
        dex
        bpl :-
        tax
        bne :+
        LIST guest_list
:       rts

main_in:
        tax
        and #J_UP
        beq :+
        dec msel
        bpl @redraw
        lda #N_ENTRIES - 1
        sta msel
        bne @redraw
:       txa
        and #J_DOWN
        beq :+
        inc msel
        lda msel
        cmp #N_ENTRIES
        bcc @redraw
        lda #0
        sta msel
        beq @redraw
:       txa
        and #J_FIRE
        beq @out
        ldx msel
        lda act_lo,x
        sta t0
        lda act_hi,x
        sta t1
        jmp (t0)
@redraw:
        jmp draw_main
@out:   rts

act_quick:
        lda #1
        bne need_name
act_group:
        lda #2
need_name:
        sta then
        lda cfg
        bne do_then
        lda #S_NAME
        jmp enter_entry
act_name:
        lda #0
        sta then
        lda #S_NAME
        jmp enter_entry
act_practice:
        jmp go_practice
act_info:
        lda #S_INFO
        sta mscr
        jsr pnl_clear
        lda #BG_PANEL
        sta pbg
        LIST info_list
        rts
act_board:
        jsr net_need
        bcs :+
        lda #0
        sta lb_page
        lda #S_BOARD
        sta mscr
        jmp ask_page
:       rts

; do_then: after a name, what the player chose it for
do_then:
        lda then
        ldx #0
        stx then
        cmp #2
        bne :+
        lda #S_GROUP
        jmp enter_entry
:       cmp #1
        bne :+
        lda #0                          ; QUICK MATCH: no group
        sta hello + 14
        sta hello + 15
        sta hello + 16
        sta hello + 17
        jmp go_lobby
:       jmp back_main

; go_lobby: HELLO's GROUP is set: the lobby, the match (the NET code)
go_lobby:
        jsr net_need
        bcs @out
        ldx #NAME_LEN - 1
:       lda cfg,x
        sta hello + 6,x
        lda cfg + NAME_LEN,x
        sta hello + 18,x
        dex
        bpl :-
        jsr panel_off
        jsr hud_clear
        lda #MODE_NET
        sta mode
        lda #0
        sta me
        jmp net_newgame
@out:   rts

go_practice:
        jsr panel_off
        lda #MODE_PRACTICE
        sta mode
        lda #0
        sta me
        jsr game_clear
        lda $D012
        eor frame
        sta rng
        lda $DC04
        ora #1
        sta rng + 1
        lda #%1110                      ; slots 1-3 are bots
        sta bots
        lda #%1111
        sta present
        jsr new_round
        jsr hud_clear
        jmp hud

; net_need: the socket open (or opened now); carry set, and the reason on
; row 1, when there is no network
net_need:
        lda net_up
        bne @ok
        lda #0
        sta netdead
        jsr net_init
        lda netdead
        bne @no
        lda #1
        sta net_up
@ok:    clc
        rts
@no:    sec
        rts

; ===========================================================================
; Typing a name or a group code: the stick picks letters, or the keyboard
; ===========================================================================
enter_entry:                            ; A = S_NAME or S_GROUP
        sta mscr
        ldx #NAME_LEN - 1
        lda #$20
:       sta fld,x
        dex
        bpl :-
        lda #0
        sta fld_pos
        lda mscr
        cmp #S_NAME
        bne @g
        lda #NAME_LEN
        sta fld_len
        lda #38                         ; A-Z 0-9 and "-"
        sta nch
        ldx #0                          ; the name so far
:       lda cfg,x
        beq draw_entry
        jsr petscii_sc
        sta fld,x
        inx
        cpx #NAME_LEN
        bne :-
        beq draw_entry
@g:     lda #4
        sta fld_len
        lda #37                         ; A-Z 0-9
        sta nch
draw_entry:
        jsr pnl_clear
        lda #BG_PANEL
        sta pbg
        LIST entry_list
        lda mscr
        cmp #S_NAME
        bne :+
        LIST ename_list
        jmp draw_field
:       LIST egroup_list
draw_field:                             ; the field at row 5, column 11
        ldy #5
        jsr pnl_row
        ldx #0
@f:     lda fld,x
        cpx fld_pos
        beq :+
        ora #BG_HI
        bne @put
:       ora #BG_FRAME                   ; the place the stick changes
@put:   pha
        txa
        clc
        adc #11
        tay
        pla
        sta (sp),y
        inx
        cpx fld_len
        bne @f
        rts

entry_in:
        sta t0
        lda ask_want                    ; asking the relay: only RUN/STOP
        beq :+
        lda kch
        cmp #3
        bne @out
        lda #0
        sta ask_want
        jmp back_main
:       lda kch
        beq @stick
        cmp #3                          ; RUN/STOP
        bne :+
        jmp back_main
:       cmp #$0D                        ; RETURN
        bne :+
        jmp entry_ok
:       cmp #$14                        ; DEL
        bne @char
        ldx fld_pos
        beq @out
        dec fld_pos
        ldx fld_pos
        lda #$20
        sta fld,x
        jmp draw_field
@char:  jsr key_sc
        bcs @out
        ldx fld_pos
        sta fld,x
        inx
        cpx fld_len
        bcs :+
        stx fld_pos
:       jmp draw_field
@out:   rts
@stick: lda t0
        and #J_FIRE
        beq :+
        jmp entry_ok
:       lda t0
        and #J_LEFT
        beq :+
        lda fld_pos
        beq @out
        dec fld_pos
        jmp draw_field
:       lda t0
        and #J_RIGHT
        beq :+
        ldx fld_pos
        inx
        cpx fld_len
        bcs @out
        stx fld_pos
        jmp draw_field
:       lda t0
        and #J_UP | J_DOWN
        beq @out
        ldx fld_pos                     ; the character's place in ent_chars
        lda fld,x
        ldy #0
:       cmp ent_chars,y
        beq :+
        iny
        cpy nch
        bne :-
        ldy #0
:       lda t0
        and #J_UP
        beq @down
        iny
        cpy nch
        bcc @set
        ldy #0
        beq @set
@down:  dey
        bpl @set
        ldy nch
        dey
@set:   lda ent_chars,y
        sta fld,x
        jmp draw_field

; key_sc: kch (PETSCII) -> A, a screen code the field takes; carry set if none
key_sc:
        lda kch
        cmp #'-'
        bne :+
        ldx nch
        cpx #38
        bne @no
        clc
        rts
:       cmp #'0'
        bcc @no
        cmp #'9' + 1
        bcc @yes
        cmp #'A'
        bcc @no
        cmp #'Z' + 1
        bcs @no
        and #$3F
@yes:   clc
        rts
@no:    sec
        rts

; entry_ok: the field -> nbuf (ASCII, $00-padded, up to the first space)
entry_ok:
        ldx #0
@c:     lda fld,x
        cmp #$20
        beq @end
        cmp #$1B                        ; letters 1-26 -> ASCII
        bcs :+
        ora #$40
:       sta nbuf,x
        inx
        cpx fld_len
        bne @c
@end:   stx t3
        lda #0
:       cpx #NAME_LEN
        bcs :+
        sta nbuf,x
        inx
        bne :-
:       lda t3
        bne :+
        MSG m_type
        rts
:       lda mscr
        cmp #S_GROUP
        bne name_ok
        ldx #3                          ; the group into HELLO
:       lda nbuf,x
        sta hello + 14,x
        dex
        bpl :-
        jmp go_lobby

name_ok:
        ldx #NAME_LEN - 1               ; the name it has, with a token: done
:       lda nbuf,x
        cmp cfg,x
        bne @new
        dex
        bpl :-
        ldx #NAME_LEN - 1
        lda #0
:       ora cfg + NAME_LEN,x
        dex
        bpl :-
        tax
        bne name_done
@new:   jsr net_need
        bcs @guest
        lda #'N'                        ; REGISTER: NAME, COOKIE
        sta ask_buf
        ldx #NAME_LEN - 1
:       lda nbuf,x
        sta ask_buf + 1,x
        dex
        bpl :-
        lda #1 + NAME_LEN + 8           ; (and the cookie: send_ask's)
        sta ask_len
        lda #'K'
        jsr ask_start
        MSG m_asking
        rts
@guest: ldx #NAME_LEN - 1               ; no network: the name, as a guest's
:       lda nbuf,x
        sta cfg,x
        lda #0
        sta cfg + NAME_LEN,x
        dex
        bpl :-
        jsr cfg_save
        ; fall through
name_done:
        lda then
        beq :+
        jmp do_then
:       jmp back_main

; on_key: KEY: status, token
on_key:
        lda rbuf + 3
        beq @ok
        cmp #1
        bne :+
        MSG m_taken
        rts
:       MSG m_badname
        rts
@ok:    ldx #NAME_LEN - 1
:       lda nbuf,x
        sta cfg,x
        lda rbuf + 4,x
        sta cfg + NAME_LEN,x
        dex
        bpl :-
        jsr cfg_save
        jmp name_done

; ===========================================================================
; Questions to the relay (REGISTER, QUERY), resent until answered
; ===========================================================================
ask_start:                              ; A = the answer's letter; ask_buf, ask_len set
        sta ask_want
        lda #0
        sta ask_tries
        sta ask_chal
        lda #25                         ; at once
        sta nf_send
        rts

send_ask:                               ; from net_poll
        inc ask_tries
        lda ask_tries
        cmp #ASK_TRIES + 1
        bcc :+
        lda #0
        sta ask_want
        jsr back_main
        MSG m_noanswer
        rts
:       lda ask_len                     ; the latest cookie: ask_buf's last 8 bytes
        sec
        sbc #8
        tay
        ldx #0
:       lda hello_cookie,x
        sta ask_buf,y
        iny
        inx
        cpx #8
        bne :-
        ldx ask_len
        dex
:       lda ask_buf,x
        sta cbuf + 4,x
        dex
        bpl :-
        lda ask_len
        clc
        adc #3
        jmp send_cbuf

send_bye:                               ; from net_poll: BYE, then the menu
        lda #'B'
        sta cbuf + 4
        lda #3 + 1
        jsr send_cbuf
        jmp menu_enter

; menu_read: a datagram while not in a match: only the answer asked for
menu_read:
        lda rbuf + 2
        cmp #'C'                        ; CHALLENGE: keep the cookie
        bne @r
        lda ask_want
        beq @out                        ; (nothing asked)
        jsr take_cookie
        bcs @out                        ; (not a whole one)
        lda ask_chal                    ; the first for this question: asked again at
        bne @out                        ; once, and the try given back. Later ones wait
        lda ask_tries                   ; for the next try, so ASK_TRIES still ends it
        beq @out                        ; (a late C, nothing sent yet: nothing to give back)
        inc ask_chal
        dec ask_tries
        lda #25
        sta nf_send
        rts
@r:     cmp #'R'                        ; REFUSED while asking: the menu, and why
        bne @ans
        lda ask_want
        beq @out
        lda #0
        sta ask_want
        jsr back_main
        ldx #<m_refused
        ldy #>m_refused
        lda rbuf + 3
        cmp #2                          ; 2: the version (the relay wants a newer one)
        bne :+
        ldx #<m_update
        ldy #>m_update
:       jmp net_msg
@ans:   cmp ask_want
        bne @out
        lda #0
        sta ask_want
        lda rbuf + 2
        cmp #'K'
        bne :+
        jmp on_key
:       cmp #'P'
        bne @out
        jmp on_page
@out:   rts

; net_refused: X/Y = the reason: back to the menu with it on row 1
net_refused:
        stx msg_x
        sty msg_y
        jsr menu_enter
        ldx msg_x
        ldy msg_y
        jmp net_msg

; ===========================================================================
; The leaderboard: QUERY a page, show the PAGE
; ===========================================================================
ask_page:
        lda #'Q'                        ; QUERY: GAME, page, NAME, COOKIE
        sta ask_buf
        ldx #3
:       lda hello + 2,x
        sta ask_buf + 1,x
        dex
        bpl :-
        lda lb_page
        sta ask_buf + 5
        ldx #NAME_LEN - 1
:       lda cfg,x
        sta ask_buf + 6,x
        dex
        bpl :-
        lda #6 + NAME_LEN + 8           ; (and the cookie: send_ask's)
        sta ask_len
        lda #'P'
        jsr ask_start
        jsr pnl_clear
        lda #BG_PANEL
        sta pbg
        LIST board_list
        LIST asking_list
        rts

on_page:                                ; page, total (2), count, rows, own row
        lda mscr
        cmp #S_BOARD
        bne @out
        lda rbuf + 4
        sta lb_total
        lda rbuf + 5
        sta lb_total + 1
        jsr pnl_clear
        lda #BG_PANEL
        sta pbg
        LIST board_list
        ldy #16                         ; "PAGE n"
        jsr pnl_row
        lda lb_page
        clc
        adc #1
        sta t0
        lda #0
        sta t1
        jsr num5
        ldy #6
        lda #3
        jsr put_num
        lda rbuf + 6
        sta lb_count
        bne :+
        LIST nobody_list
@out:   rts
:       lda #<(rbuf + 7)
        sta dp
        lda #>(rbuf + 7)
        sta dp + 1
        lda #4
        sta lr
@row:   jsr show_row
        inc lr
        dec lb_count
        bne @row
        ldy #0                          ; the asker's own row, when ranked
        lda (dp),y
        iny
        ora (dp),y
        beq @out
        lda #BG_HI
        sta pbg
        lda #15
        sta lr
        jsr show_row
        lda #BG_PANEL
        sta pbg
        rts

; show_row: the ROW at (dp) on panel row lr; dp moves past it
show_row:
        ldy lr
        jsr pnl_bar
        ldy #0                          ; rank, 3 places at column 1
        lda (dp),y
        sta t0
        iny
        lda (dp),y
        sta t1
        jsr num5
        ldy #1
        lda #3
        jsr put_num
        lda dp                          ; the name at column 5
        clc
        adc #2
        sta tx
        lda dp + 1
        adc #0
        sta tx + 1
        jsr name_sc
        lda #<tbuf
        sta tx
        lda #>tbuf
        sta tx + 1
        ldy lr
        ldx #5
        jsr pnl_text
        ldy #10                         ; wins: 4 places at column 14
        ldx #14
        lda #4
        jsr row_num
        ldy #12                         ; kills: 5 at column 19
        ldx #19
        lda #5
        jsr row_num
        ldy #14                         ; deaths: 4 at column 25
        ldx #25
        lda #4
        jsr row_num
        clc
        lda dp
        adc #2 + NAME_LEN + 8
        sta dp
        bcc :+
        inc dp + 1
:       rts

row_num:                                ; the word at (dp)+Y, A places at column X
        sta t3
        stx mi
        lda (dp),y
        sta t0
        iny
        lda (dp),y
        sta t1
        jsr num5
        ldy lr
        jsr pnl_row
        ldy mi
        lda t3
        jmp put_num

board_in:
        tax
        lda kch
        cmp #3
        beq @back
        txa
        and #J_FIRE
        bne @back
        txa
        and #J_LEFT
        beq :+
        lda lb_page
        beq @out
        dec lb_page
        jmp ask_page
:       txa
        and #J_RIGHT
        beq @out
        lda lb_page                     ; another page if (page + 1) * 10 < total
        clc
        adc #1
        sta t0
        lda #0
        sta t1
        asl t0                          ; * 10 = * 8 + * 2
        rol t1
        lda t0
        sta t2
        lda t1
        sta t3
        asl t0
        rol t1
        asl t0
        rol t1
        clc
        lda t0
        adc t2
        sta t0
        lda t1
        adc t3
        sta t1
        lda t0                          ; t1:t0 < total?
        cmp lb_total
        lda t1
        sbc lb_total + 1
        bcs @out
        inc lb_page
        jmp ask_page
@back:  lda #0
        sta ask_want
        jmp back_main
@out:   rts

info_in:
        and #J_FIRE
        bne :+
        lda kch
        cmp #3
        bne @out
:       jmp back_main
@out:   rts

; ===========================================================================
; ARENA.CFG: NAME and token on the game's disk
; ===========================================================================
; A drive that was just reset or switched on fails a LOAD for a second or two
; (the C64U, 2026-12-10: the game then started with no name). Any failure
; but FILE NOT FOUND is tried again every half second, for 4 s
cfg_load:
        lda #0                          ; no KERNAL messages
        jsr K_SETMSG
        lda #8
        sta cfg_try
@again: jsr cfg_name                    ; secondary 0: to cfg, not the file's address
        lda #0
        ldx #<cfg
        ldy #>cfg
        jsr K_LOAD
        bcc @got
        cmp #4                          ; FILE NOT FOUND: no name yet
        beq @none
        dec cfg_try
        beq @none
        ldx #50                         ; half a second: $D012 is 0 twice a frame
:       lda $D012
        bne :-
:       lda $D012
        beq :-
        dex
        bne :--
        jmp @again
@got:
        ldx #0                          ; a name of A-Z 0-9 "-", then $00s
@c:     lda cfg,x
        beq @pad
        cmp #'-'
        beq @ok
        cmp #'0'
        bcc @none
        cmp #'9' + 1
        bcc @ok
        cmp #'A'
        bcc @none
        cmp #'Z' + 1
        bcs @none
@ok:    inx
        cpx #NAME_LEN
        bne @c
        rts
@pad:   lda cfg,x
        bne @none
        inx
        cpx #NAME_LEN
        bne @pad
        rts
@none:  ldx #CFG_LEN - 1
        lda #0
:       sta cfg,x
        dex
        bpl :-
        rts

; cfg_save: the display holds a still picture (disk_quiet: no raster
; interrupt) while the KERNAL talks to the drive. The file is read back and
; compared, not checked through the drive's error channel: the TRX64 core's
; drive (C64U, 2026-12-09) hangs the KERNAL on a read of channel 15
cfg_save:
        MSG m_saving
        jsr disk_quiet
        lda #f_scr_end - f_scr          ; scratch the old file
        ldx #<f_scr
        ldy #>f_scr
        jsr K_SETNAM
        lda #15
        ldx dev
        ldy #15
        jsr K_SETLFS
        jsr K_OPEN
        bcs @nodrive
        lda #15
        jsr K_CLOSE
        jsr cfg_name
        lda #<cfg
        sta t0
        lda #>cfg
        sta t1
        lda #t0
        ldx #<(cfg + CFG_LEN)
        ldy #>(cfg + CFG_LEN)
        jsr K_SAVE
        bcs @nodrive
        jsr cfg_name                    ; read it back after it
        lda #0
        ldx #<(cfg + CFG_LEN)
        ldy #>(cfg + CFG_LEN)
        jsr K_LOAD
        bcs @bad
        cpx #<(cfg + 2 * CFG_LEN)       ; as long as it was written
        bne @bad
        cpy #>(cfg + 2 * CFG_LEN)
        bne @bad
        ldx #CFG_LEN - 1                ; and the same
:       lda cfg,x
        cmp cfg + CFG_LEN,x
        bne @bad
        dex
        bpl :-
        MSG m_saved
        jmp disk_resume
@bad:   MSG m_notsaved
        jmp disk_resume
@nodrive:
        MSG m_nodrive
        jmp disk_resume

cfg_name:                               ; SETNAM "ARENA.CFG", SETLFS 1,dev,0
        lda #f_cfg_end - f_cfg
        ldx #<f_cfg
        ldy #>f_cfg
        jsr K_SETNAM
        lda #1
        ldx dev
        ldy #0
        jmp K_SETLFS


; ===========================================================================
; VICX.RLY: the relay, every VIC-X game's
; ===========================================================================
; One line of ASCII text made on a PC, the relay as host[:port]
; (arena.nebulasleuth.com:6465, 192.168.1.200), at the root of /SD, else
; /Usb0, else /Usb1, else in the Ultimate's home folder: where every VIC-X
; game looks for VICX.ID. Read once at the start through the command
; interface's DOS target; c_open's host and port then come from it. A file
; that is missing, or not such a line (a host of 1-63 characters, a port of
; 1-65535), leaves the built-in relay.
RLY_MAX = 80                            ; the bytes read
rly_load:
        lda UCI_CMD                     ; (no interface: the built-in relay)
        cmp #$C9
        bne @r
        lda #CT_ABORT | CT_CLRERR       ; as it was left: aborted, its error
        sta UCI_CTRL                    ; cleared, idle
        ldx #0
        ldy #0
:       lda UCI_CTRL
        and #ST_STATE
        beq :+
        dex
        bne :-
        dey
        bne :-
:       lda #0
        sta rl_d
@dir:   ldx rl_d
        lda rl_dl,x
        ldy rl_dh,x
        jsr dos_cmd
        bcs @next
        lda #<c_rlo
        ldy #>c_rlo
        jsr dos_cmd
        bcc @read
@next:  inc rl_d
        lda rl_d
        cmp #4
        bcc @dir
@r:     rts
@read:  lda #0
        sta rlen
        lda #<c_rlr                     ; (judged by its bytes: the status
        ldy #>c_rlr                     ; comes after the data)
        jsr dos_cmd
        jsr rly_parse
        lda #<c_rlc
        ldy #>c_rlc
        ; falls into dos_cmd

; dos_cmd: the command A:Y (length, then the bytes) to its end: the reply in
; rbuf (rlen), the status in sbuf. Carry clear when the status is 00 (OK).
; Given up after some 20 s (a folder change reads its whole listing, long
; on a full card), the command aborted: carry set.
dos_cmd:
        tax
        jsr uci_issue
        lda #0
        sta rl_w
        sta rl_w + 1
        lda #8
        sta rl_w + 2
@wait:  jsr uci_ready
        bcs @done
        inc rl_w
        bne @wait
        inc rl_w + 1
        bne @wait
        dec rl_w + 2
        bne @wait
        lda #CT_ABORT | CT_CLRERR
        sta UCI_CTRL
        sec
        rts
@done:  jsr uci_collect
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

; rbuf (rlen bytes) as host[:port] into c_open, or nothing changed.
rly_parse:
        ldx #0
        lda rlen                        ; (a UTF-8 mark at the start: passed)
        cmp #3
        bcc @sp
        lda rbuf
        cmp #$EF
        bne @sp
        lda rbuf + 1
        cmp #$BB
        bne @sp
        lda rbuf + 2
        cmp #$BF
        bne @sp
        ldx #3
@sp:    cpx rlen                        ; spaces and tabs before it: passed
        bcs @b1
        lda rbuf,x
        cmp #' '
        beq :+
        cmp #9
        bne @host
:       inx
        bne @sp
@host:  stx rl_s
@hc:    cpx rlen                        ; the host: to ":", a space or a
        bcs @hend                       ; control character, or the end
        lda rbuf,x
        cmp #':'
        beq @hend
        cmp #'!'
        bcc @hend
        cmp #$7F
        bcs @b1
        inx
        bne @hc                         ; (always: rlen is at most RLY_MAX)
@b1:    rts
@hend:  txa
        sec
        sbc rl_s
        beq @b1
        cmp #RLY_HOST + 1
        bcs @b1
        sta rl_n
        lda #<RELAY_PORT                ; no port: the built-in one
        sta rl_p
        lda #>RELAY_PORT
        sta rl_p + 1
        cpx rlen
        bcs @nop
        lda rbuf,x
        cmp #':'
        beq @port
@nop:   jmp @ok
@port:  lda #0                          ; the port: digits, to a space or a
        sta rl_p                        ; control character, or the end
        sta rl_p + 1
        inx
        cpx rlen
        bcs @bad
        lda rbuf,x
        cmp #'!'
        bcc @bad
@pd:    cpx rlen
        bcs @pend
        lda rbuf,x
        cmp #'!'
        bcc @pend
        sec
        sbc #'0'
        cmp #10
        bcs @bad
        pha
        asl rl_p                        ; rl_p * 10 + the digit, to 65535
        rol rl_p + 1
        bcs @badp
        lda rl_p
        sta rl_q
        lda rl_p + 1
        sta rl_q + 1
        asl rl_p
        rol rl_p + 1
        bcs @badp
        asl rl_p
        rol rl_p + 1
        bcs @badp
        lda rl_p
        clc
        adc rl_q
        sta rl_p
        lda rl_p + 1
        adc rl_q + 1
        sta rl_p + 1
        bcs @badp
        pla
        clc
        adc rl_p
        sta rl_p
        bcc :+
        inc rl_p + 1
        beq @bad
:       inx
        bne @pd
@badp:  pla
@bad:   rts
@pend:  lda rl_p
        ora rl_p + 1
        beq @bad
@ok:    ldy #0                          ; into c_open
        ldx rl_s
:       lda rbuf,x
        sta c_host,y
        inx
        iny
        cpy rl_n
        bne :-
        lda #0
        sta c_host,y
        tya
        clc
        adc #5                          ; NET_T, N_UDP, the port, the 0
        sta c_open
        lda rl_p
        sta c_open + 3
        lda rl_p + 1
        sta c_open + 4
        rts

; ===========================================================================
.rodata
prow_lo:
.repeat P_H, i
        .byte <(HUD_SCR + (P_TOP + i) * 40 + P_LEFT)
.endrepeat
prow_hi:
.repeat P_H, i
        .byte >(HUD_SCR + (P_TOP + i) * 40 + P_LEFT)
.endrepeat
p10_lo:     .byte <10000, <1000, <100, <10, <1
p10_hi:     .byte >10000, >1000, >100, >10, >1
kd_keys:    .byte $91, $11, $9D, $1D, $0D, $20, 'W', 'S', 'A', 'D'
kd_bits:    .byte J_UP, J_DOWN, J_LEFT, J_RIGHT, J_FIRE, J_FIRE, J_UP, J_DOWN, J_LEFT, J_RIGHT
in_lo:      .byte <main_in, <entry_in, <entry_in, <board_in, <info_in
in_hi:      .byte >main_in, >entry_in, >entry_in, >board_in, >info_in
act_lo:     .byte <act_quick, <act_group, <act_practice, <act_board, <act_name, <act_info
act_hi:     .byte >act_quick, >act_group, >act_practice, >act_board, >act_name, >act_info
ent_chars:  .byte $20
            .repeat 26, i
            .byte i + 1
            .endrepeat
            .byte $30, $31, $32, $33, $34, $35, $36, $37, $38, $39, $2D
c_rlo:      .byte 11, 1, $02, $01, "VICX.RLY" ; DOS: open to read
c_rlr:      .byte 4, 1, $04, RLY_MAX, 0 ; read
c_rlc:      .byte 2, 1, $03             ; close
c_rsd:      .byte 5, 1, $11, "/SD"      ; change to /SD
c_ru0:      .byte 7, 1, $11, "/Usb0"
c_ru1:      .byte 7, 1, $11, "/Usb1"
c_rhm:      .byte 2, 1, $17             ; the home folder
rl_dl:      .byte <c_rsd, <c_ru0, <c_ru1, <c_rhm
rl_dh:      .byte >c_rsd, >c_ru0, >c_ru1, >c_rhm
f_cfg:      .byte "ARENA.CFG"
f_cfg_end:
f_scr:      .byte "S0:ARENA.CFG"
f_scr_end:
m_arena:    .byte 1, 18, 5, 14, 1       ; "ARENA"
ent_lo:     .byte <e_quick, <e_group, <e_prac, <e_board, <e_name, <e_info
ent_hi:     .byte >e_quick, >e_group, >e_prac, >e_board, >e_name, >e_info
e_quick:    SC "QUICK MATCH"
e_group:    SC "JOIN A GROUP"
e_prac:     SC "PRACTICE"
e_board:    SC "LEADERBOARD"
e_name:     SC "NAME"
e_info:     SC "INFORMATION"
main_list:  .byte 1, 10
            SC "A R E N A"
            .byte 17, 3
            SC "STICK UP, DOWN AND FIRE"
            .byte $FF
name_list:  .byte 15, 7
            SC "NAME:"
            .byte $FF
noname_list: .byte 15, 9
            SC "NO NAME YET"
            .byte $FF
guest_list: .byte 16, 2
            SC "A GUEST: NOT ON THE BOARD"
            .byte $FF
entry_list: .byte 8, 3
            SC "STICK UP, DOWN: A LETTER"
            .byte 9, 3
            SC "LEFT, RIGHT: THE PLACE"
            .byte 10, 3
            SC "OR TYPE IT, DEL TO RUB OUT"
            .byte 12, 3
            SC "FIRE OR RETURN: DONE"
            .byte 13, 3
            SC "RUN/STOP: BACK"
            .byte $FF
ename_list: .byte 1, 10
            SC "YOUR NAME"
            .byte 15, 3
            SC "1-8 OF A-Z, 0-9 AND -"
            .byte $FF
egroup_list: .byte 1, 9
            SC "GROUP CODE"
            .byte 15, 3
            SC "1-4 OF A-Z AND 0-9: FRIENDS"
            .byte 16, 3
            SC "WITH THE SAME CODE MEET"
            .byte $FF
board_list: .byte 1, 9
            SC "LEADERBOARD"
            .byte 3, 1
            SC "RNK NAME     WINS KILLS DTHS"
            .byte 16, 1
            SC "PAGE"
            .byte 17, 1
            SC "LEFT, RIGHT: PAGE  FIRE: BACK"
            .byte $FF
asking_list: .byte 8, 6
            SC "ASKING THE RELAY"
            .byte $FF
nobody_list: .byte 8, 6
            SC "NOBODY ON IT YET"
            .byte $FF
info_list:  .byte 1, 9
            SC "INFORMATION"
            .byte 3, 2
            SC "JOYSTICK IN PORT 2"
            .byte 4, 2
            SC "LEFT, RIGHT  TURN"
            .byte 5, 2
            SC "UP           THRUST"
            .byte 6, 2
            SC "DOWN         BRAKE"
            .byte 7, 2
            SC "FIRE         SHOOT"
            .byte 8, 2
            SC "RUN/STOP     TO THE MENU"
            .byte 10, 2
            SC .sprintf("FIRST TO %d KILLS, OR THE", WIN_SCORE)
            .byte 11, 2
            SC .sprintf("MOST KILLS IN %d MINUTES", ROUND_MIN)
            .byte 13, 2
            SC "RELAY:"
            .byte 14, 2
            SCX RELAY_HOST
            .byte 17, 2
            SC "FIRE: BACK"
            .byte $FF
m_type:     SC "TYPE A NAME FIRST"
m_asking:   SC "ASKING THE RELAY"
m_badname:  SC "THE RELAY DOES NOT TAKE IT"
m_noanswer: SC "THE RELAY DOES NOT ANSWER"
m_saved:    SC "SAVED IN ARENA.CFG"
m_notsaved: SC "NOT SAVED: CHECK THE DISK"
m_saving:   SC "SAVING ARENA.CFG"
m_nodrive:  SC "NO DRIVE: NOT SAVED"

.bss
rl_d:     .res 1                        ; rly_load: the place tried
rl_w:     .res 3                        ; dos_cmd: the wait
rl_s:     .res 1                        ; rly_parse: the host's start,
rl_n:     .res 1                        ; its length,
rl_p:     .res 2                        ; the port,
rl_q:     .res 2                        ; the port * 2
mode:     .res 1
mscr:     .res 1                        ; S_*
msel:     .res 1                        ; the main screen's entry
then:     .res 1                        ; after the name: 1 quick match, 2 group
prs:      .res 1
kch:      .res 1
kprev:    .res 1
joy_prev: .res 1
joy_rep:  .res 1
pbg:      .res 1
mi:       .res 1
lr:       .res 1
lz:       .res 1
dev:      .res 1
cfg_try:  .res 1
was_over: .res 1
net_up:   .res 1
leaving:  .res 1
msg_x:    .res 1
msg_y:    .res 1
fld:      .res NAME_LEN
fld_len:  .res 1
fld_pos:  .res 1
nch:      .res 1
nbuf:     .res NAME_LEN
ask_want: .res 1                        ; the answer's letter, 0: nothing asked
ask_len:  .res 1
ask_tries: .res 1
ask_chal: .res 1                        ; a CHALLENGE has had its try given back
ask_buf:  .res 24                       ; REGISTER 17 bytes, QUERY 22
lb_page:  .res 1
lb_count: .res 1
lb_total: .res 2
numbuf:   .res 5
tbuf:     .res 24
cfg:      .res CFG_LEN + 32             ; (room for a file longer than it should be)
