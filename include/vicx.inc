; SPDX-License-Identifier: GPL-3.0-or-later
; Copyright (C) 2026 Michael Hartman
;
; vicx.inc - VIC-X register names for ca65
;
; Follows the VIC-X spec register map (draft, spec rev 30, 2026-11-10).
; Direct registers exist only after the unlock sequence; while locked,
; $D040-$D06F are plain VIC-II mirrors of $D000-$D02F.

.ifndef VICX_INC_INCLUDED
VICX_INC_INCLUDED = 1

; --- Unlock -------------------------------------------------------------
VICX_UNLOCK     = $D06F         ; write $56,$58,$21 ("VX!") to unlock, $00 to relock
VICX_KEY1       = $56           ; 'V'
VICX_KEY2       = $58           ; 'X'
VICX_KEY3       = $21           ; '!'
VICX_RELOCK     = $00

; --- Direct registers ($D040-$D06A) -------------------------------------
VICX_ID0        = $D040         ; R  $56
VICX_ID1        = $D041         ; R  $58
VICX_VERSION    = $D042         ; R  spec version, major in high nibble
VICX_CAP_VRAM   = $D043         ; R  VRAM size in 8 KB units ($10 = 128 KB)
VICX_CAP_XRAM   = $D044         ; R  XRAM size in MB
VICX_CAP_SPR    = $D045         ; R  sprite table entries
VICX_CAP_SPRLINE = $D046        ; R  sprites per raster line
VICX_CAP_FEAT   = $D047         ; R  feature bits (VICX_FEAT_*)
VICX_CTRL       = $D048         ; RW control bits (VICX_CTRL_*)
VICX_IRQ_EN     = $D049         ; RW IRQ enable (VICX_IRQ_*)
VICX_IRQ_STAT   = $D04A         ; RW IRQ status, write 1 to clear
VICX_FRAME      = $D04B         ; R  frame counter, wraps at 256

VICX_P0_ADDR    = $D04C         ; RW port 0 address, 18 bits, little endian
VICX_P0_ADDRL   = $D04C         ;    bits 0-7
VICX_P0_ADDRM   = $D04D         ;    bits 8-15
VICX_P0_ADDRH   = $D04E         ;    bits 0-1: addr 16-17; bits 3-7: step code
VICX_P0_DATA    = $D04F         ; RW read/write at port 0, then step

VICX_P1_ADDR    = $D050
VICX_P1_ADDRL   = $D050
VICX_P1_ADDRM   = $D051
VICX_P1_ADDRH   = $D052
VICX_P1_DATA    = $D053

VICX_W0_PAGEL   = $D054         ; RW window 0 page bits 0-7
VICX_W0_PAGEH   = $D055         ; RW window 0 page bits 8-10
VICX_W0_SLOT    = $D056         ; RW bits 0-2 slot, bit 7 enable
VICX_W1_PAGEL   = $D057
VICX_W1_PAGEH   = $D058
VICX_W1_SLOT    = $D059
VICX_DMA_CMD    = $D05A         ; W start descriptor 0-3; R bit 7 busy
VICX_CAP_BLIT   = $D05B         ; R optional blitter operations (VICX_BLIT_*)
;
; v2 (spec 0.2 draft).  Present only when CAP_FEAT bit 7 (VICX_FEAT_FEAT2)
; is set; on v1 these read $FF.  Each feature has its CAP_FEAT2 bit.
VICX_CAP_FEAT2  = $D05C         ; R  v2 feature bits (VICX_FEAT2_*)
VICX_P0_OFS     = $D05D         ; RW port 0 offset, 0-255 (X7)
VICX_P0_ODATA   = $D05E         ; RW read/write at port 0 address + offset; nothing steps
VICX_P1_OFS     = $D05F         ; RW port 1 offset (X7)
VICX_P1_ODATA   = $D060         ; RW as P0_ODATA, for port 1
VICX_MATH_A     = $D061         ; RW operand A, 16 bits, low byte first (X6)
VICX_MATH_AL    = $D061
VICX_MATH_AH    = $D062
VICX_MATH_B     = $D063         ; RW operand B, 16 bits
VICX_MATH_BL    = $D063
VICX_MATH_BH    = $D064
VICX_MATH_OP    = $D065         ; W  start an operation (VICX_MATH_*); R bit 7 busy, bit 0 divide by zero
;                                  Check VICX_FEAT2_MATH before waiting on bit 7: without
;                                  the maths unit (or on v1) $D065 reads $FF, busy forever.
VICX_MATH_R     = $D066         ; R  product (32 bits), or quotient $D066-67 and remainder $D068-69
VICX_MATH_R0    = $D066
VICX_MATH_R1    = $D067
VICX_MATH_R2    = $D068
VICX_MATH_R3    = $D069
VICX_MATH_QUOT  = $D066
VICX_MATH_REM   = $D068
VICX_STATUS2    = $D06A         ; R  v2 status, no bits defined yet (reads 0)

; --- CTRL bits ----------------------------------------------------------
VICX_CTRL_L0     = $01          ; layer 0 on
VICX_CTRL_L1     = $02          ; layer 1 on
VICX_CTRL_SPR    = $04          ; sprite engine on
VICX_CTRL_PALMAP = $08          ; VIC-II colours through palette entries 0-15
VICX_CTRL_BGTRANS = $10         ; VIC-II background colour transparent
VICX_CTRL_NOBADL = $20          ; v2 (X8): VIC-II graphics hidden, no badlines

; --- CAP_FEAT bits ------------------------------------------------------
VICX_FEAT_TILES   = $01
VICX_FEAT_BITMAP  = $02
VICX_FEAT_SPRITES = $04
VICX_FEAT_BLITTER = $08
VICX_FEAT_WINDOWS = $10
VICX_FEAT_KAWARI  = $40         ; v2: Kawari front-end present
VICX_FEAT_FEAT2   = $80         ; v2: CAP_FEAT2 ($D05C) is valid

; --- CAP_FEAT2 bits (v2) ------------------------------------------------
VICX_FEAT2_HIRES   = $01        ; X1 hires (640-pixel) layers
VICX_FEAT2_BITMAP2 = $02        ; X2 2-bit bitmap layers
VICX_FEAT2_TEXT    = $04        ; X3 text layers
VICX_FEAT2_OPAQUE0 = $08        ; X4 opaque colour 0
VICX_FEAT2_PIXBLIT = $10        ; X5 pixel blitter
VICX_FEAT2_MATH    = $20        ; X6 maths unit
VICX_FEAT2_PORTOFS = $40        ; X7 port offsets
VICX_FEAT2_NOBADL  = $80        ; X8 no-badlines bit

; --- MATH_OP codes (v2, X6) ---------------------------------------------
VICX_MATH_MULU  = 0             ; unsigned 16x16 -> 32
VICX_MATH_MULS  = 1             ; signed 16x16 -> 32
VICX_MATH_DIVU  = 2             ; unsigned 16/16: quotient, remainder
VICX_MATH_DIVS  = 3             ; signed, truncated toward zero; remainder has A's sign
VICX_MATH_BUSY  = $80           ; MATH_OP read
VICX_MATH_DIV0  = $01           ; MATH_OP read: the last multiply or divide was a divide by zero

; --- IRQ bits -----------------------------------------------------------
VICX_IRQ_SPRCOL = $01
VICX_IRQ_DMA    = $02
VICX_IRQ_FRAME  = $04

; --- Port step codes (value for bits 3-7 of Px_ADDRH) -------------------
; Step index n (0-15) goes in bits 3-6; bit 7 steps backwards.
VICX_STEP_0     = 0  << 3
VICX_STEP_1     = 1  << 3
VICX_STEP_2     = 2  << 3
VICX_STEP_4     = 3  << 3
VICX_STEP_8     = 4  << 3
VICX_STEP_16    = 5  << 3
VICX_STEP_32    = 6  << 3
VICX_STEP_40    = 7  << 3
VICX_STEP_64    = 8  << 3
VICX_STEP_80    = 9  << 3
VICX_STEP_128   = 10 << 3
VICX_STEP_160   = 11 << 3
VICX_STEP_256   = 12 << 3
VICX_STEP_320   = 13 << 3
VICX_STEP_512   = 14 << 3
VICX_STEP_640   = 15 << 3
VICX_STEP_BACK  = $80

; --- Port address space -------------------------------------------------
VICX_VRAM_BASE  = $00000        ; $00000-$1FFFF VRAM
VICX_REG_BASE   = $20000        ; $20000 and up: register space
VICX_PALETTE    = $20000        ; 256 entries x 4 bytes (R, G, B, spare)
VICX_SPRITES    = $20400        ; 128 entries x 8 bytes
VICX_LAYER0     = $20800        ; 32 bytes
VICX_LAYER1     = $20820        ; 32 bytes
VICX_MIXSETUP   = $20840        ; layer order and sprite engine setup
VICX_DMADESC    = $20880        ; 4 descriptors x 32 bytes
VICX_DMALIST    = $2085C        ; a DMA list's address in VRAM (3 bytes; optional)
VICX_COLLIST    = $20900        ; collision list

; --- Layer setup (32 bytes per layer at VICX_LAYER0 / VICX_LAYER1) -------
; Field layout as in the spec (mode byte bits and stride range decided 2026-11-10).
VICX_L_MODE     = 0             ; +0  mode, tile size, double width
VICX_L_MAPSIZE  = 1             ; +1  map width and height codes
VICX_L_BASE     = 2             ; +2-+4 map or bitmap base in VRAM
VICX_L_TILEBASE = 5             ; +5-+7 tile data base in VRAM
VICX_L_SCROLLX  = 8             ; +8-+9
VICX_L_SCROLLY  = 10            ; +10-+11
VICX_L_STRIDE   = 12            ; +12-+13 bitmap bytes per line, bits 0-10 (0-1024; 0 repeats a line)
VICX_L_PALBANK  = 14            ; +14 palette bank for 4-bit bitmaps (bits 0-3); 2-bit bitmaps (v2, X2): bits 4-5 the group of four in the bank; text (X3): the foreground bank; 1-bit (X3): the foreground entry
VICX_L_TEXTBG   = 15            ; +15 v2 (X3) text and 1-bit: background entry (0 transparent unless OPAQUE0)
VICX_L_ATTRBASE = 16            ; +16-+18 v2 (X3) text: attribute base in VRAM, a byte per cell
VICX_L_CURSX    = 19            ; +19 v2 (X3) text: cursor column
VICX_L_CURSY    = 20            ; +20 v2 (X3) text: cursor row; 255 = no cursor
VICX_L_CURSLN   = 21            ; +21 v2 (X3) text: bits 0-2 first line, 3-5 last line, bit 6 blink
VICX_L_BLINK    = 22            ; +22 v2 (X3) text: blink period in frames (0 holds the phase)

VICX_LMODE_TILE4   = $00        ; bits 0-1: mode
VICX_LMODE_TILE8   = $01
VICX_LMODE_BITMAP4 = $02
VICX_LMODE_BITMAP8 = $03
VICX_LMODE_TILE16  = $04        ; 16x16 tiles
VICX_LMODE_DOUBLE  = $08        ; double-width pixels (160 across)
VICX_LMODE_OPAQUE0 = $10        ; v2 (X4): colour 0 drawn, not transparent
VICX_LMODE_EXT     = $60        ; v2: bits 5-6 extended mode; 00 the mode in bits 0-1 (v1)
VICX_LMODE_BITMAP2 = $20        ; v2 (X2): 2-bit bitmap, four pixels a byte, left in bits 7-6; bits 0-2 ignored, write 0
VICX_LMODE_TEXT    = $40        ; v2 (X3): text layer, 8x8 cells; bits 0-2 ignored, write 0
VICX_LMODE_BITMAP1 = $60        ; v2 (X3): 1-bit bitmap, eight pixels a byte, left in bit 7; bits 0-2 ignored, write 0
VICX_LMODE_TEXTSWAP = $01       ; v2 (X3) text: the two character sets swapped (decided 2026-11-30)
VICX_LMODE_HIRES   = $80        ; v2 (X1): 640 across, two pixels per C64 pixel; 4-bit bitmaps, 4-bit 16x16 tiles and the extended modes (8-bit and 8x8 tiles: reserved)

; Text attribute byte (v2, X3), as in Kawari's text mode
VICX_ATTR_BLINK   = $10         ; bits 0-3: foreground colour in the +14 bank
VICX_ATTR_ULINE   = $20         ; underline (line 7 of the cell)
VICX_ATTR_REVERSE = $40
VICX_ATTR_SET2    = $80         ; second character set (tile base + 2 KB)

; Map size (+1): bits 0-1 width, bits 2-3 height, in tiles
VICX_MAP_W32    = $00
VICX_MAP_W64    = $01
VICX_MAP_W128   = $02
VICX_MAP_W256   = $03
VICX_MAP_H32    = $00
VICX_MAP_H64    = $04
VICX_MAP_H128   = $08
VICX_MAP_H256   = $0C

; Tile map entry (16 bits, little endian)
VICX_TILE_FLIPX = $0400
VICX_TILE_FLIPY = $0800
VICX_TILE_BANK  = $1000         ; multiply by the palette bank (0-15), 4-bit tiles

; Layer order ($20840): a 2-bit priority per source, higher = in front.
; Equal priorities fall back to: VIC-II, layer 0, layer 1 (front to back).
VICX_ORDER      = VICX_MIXSETUP
VICX_ORDER_L0   = 0             ; shift of each source's priority field
VICX_ORDER_L1   = 2
VICX_ORDER_VIC  = 4
VICX_ORDER_SPR  = 6

; Sprite engine status ($20841), written at the start of each frame for the
; frame that just ended
VICX_SPRSTAT          = VICX_MIXSETUP + 1
VICX_SPRSTAT_OVERFLOW = $01     ; a line dropped sprites
VICX_SPRSTAT_COLLFULL = $02     ; more colliding pairs than the list holds

; Collision list ($20900): count, then up to 127 pairs (lower entry first)

; Wide window ($20842-$20845): how far each edge of the display window moves
; into the border.  0 = the 320x200 area; values stop at the visible edge,
; so $FF = all of it.  (0,0) is the top-left of the window as widened.
VICX_WIDE_LEFT   = VICX_MIXSETUP + 2    ; pixels, latched per line
VICX_WIDE_RIGHT  = VICX_MIXSETUP + 3    ; pixels, latched per line
VICX_WIDE_TOP    = VICX_MIXSETUP + 4    ; lines, latched per frame
VICX_WIDE_BOTTOM = VICX_MIXSETUP + 5    ; lines, latched per frame

; --- CPU windows ($D054-$D059) ---------------------------------------
; Wn_PAGEL/H: 8 KB page of XRAM (11 bits).  Wn_SLOT: slot code | VICX_SLOT_ON.
; XRAM is the REU's memory; CAP_XRAM gives its size in MB.
VICX_SLOT_2000  = 0
VICX_SLOT_4000  = 1
VICX_SLOT_6000  = 2
VICX_SLOT_8000  = 3
VICX_SLOT_A000  = 4
VICX_SLOT_E000  = 5             ; codes 6 and 7 are not allowed: window off
VICX_SLOT_ON    = $80

; --- DMA descriptor (32 bytes at VICX_DMADESC + n * 32) ---------------
VICX_D_OP       = 0             ; VICX_DMA_COPY / _FILL / _MASKED
VICX_D_FLAGS    = 1             ; source and destination space, 2D, IRQ
VICX_D_SRC      = 2             ; +2-+5
VICX_D_DST      = 6             ; +6-+9
VICX_D_LEN      = 10            ; +10-+11 length, or width when 2D (0 = nothing)
VICX_D_HEIGHT   = 12            ; +12-+13 rows when 2D
VICX_D_SSTRIDE  = 14            ; +14-+15
VICX_D_DSTRIDE  = 16            ; +16-+17
VICX_D_FILL     = 18
VICX_D_TRANS    = 19
VICX_D_NEXT     = 20            ; next descriptor 0-3, or VICX_DMA_NONE
VICX_D_PIXMODE  = 28            ; v2 (X5) PIXCOPY/PIXFILL: depth, raster operation, skip
VICX_D_SPIX     = 29            ; v2 (X5) source: first pixel inside the first byte
VICX_D_DPIX     = 30            ; v2 (X5) destination: first pixel inside the first byte

VICX_DMA_COPY     = 0
VICX_DMA_FILL     = 1
VICX_DMA_MASKED   = 2
VICX_DMA_EXPAND   = 3             ; optional: CAP_BLIT bit 0
VICX_DMA_EXPAND_MASKED = 4
VICX_DMA_REMAP    = 5             ; optional: CAP_BLIT bit 1 (table at +21-+23)
VICX_DMA_SCALED   = 6             ; optional: CAP_BLIT bit 2 (8.8 steps at +24-+27)
VICX_DMA_PIXCOPY  = 7             ; v2 (X5): CAP_BLIT bit 5; VRAM only, +28-+30
VICX_DMA_PIXFILL  = 8
VICX_PIX_1BIT     = $00         ; +28 bits 0-1: depth; the leftmost pixel in the high bits
VICX_PIX_2BIT     = $01
VICX_PIX_4BIT     = $02
VICX_PIX_8BIT     = $03
VICX_PIX_COPY     = $00         ; +28 bits 2-3: raster operation with the destination pixel
VICX_PIX_OR       = $04
VICX_PIX_AND      = $08
VICX_PIX_XOR      = $0C
VICX_PIX_SKIP     = $10         ; +28 bit 4: PIXCOPY leaves pixels equal to +19 alone
VICX_DMA_SRC_C64  = $00         ; C64 RAM (64 KB, never ROM or I/O)
VICX_DMA_SRC_VRAM = $01         ; the port address space: VRAM and registers
VICX_DMA_SRC_XRAM = $02
VICX_DMA_DST_C64  = $00
VICX_DMA_DST_VRAM = $04
VICX_DMA_DST_XRAM = $08
VICX_DMA_2D       = $10
VICX_DMA_IRQ      = $20         ; raise IRQ_STAT bit 1 when the chain ends
VICX_DMA_MIRROR   = $40         ; optional: CAP_BLIT bit 3
VICX_DMA_BACKWARD = $80
VICX_DMA_NONE     = $FF
VICX_DMA_BUSY     = $80         ; DMA_CMD read
VICX_DMA_LIST     = $04         ; DMA_CMD write: run a list in VRAM (optional)
VICX_BLIT_EXPAND  = $01         ; CAP_BLIT bits
VICX_BLIT_REMAP   = $02
VICX_BLIT_SCALED  = $04
VICX_BLIT_DIRECTION = $08
VICX_BLIT_LIST    = $10
VICX_BLIT_PIXEL   = $20         ; v2 (X5): PIXCOPY and PIXFILL

; --- Sprite table entry (8 bytes at VICX_SPRITES + n * 8) ---------------
VICX_S_XL       = 0             ; X bits 0-7 (display-window pixels)
VICX_S_XH       = 1             ; bits 0-1 X 8-9, 2-3 width, 4-5 height, 6 flip X, 7 flip Y
VICX_S_YL       = 2             ; Y bits 0-7 (display-window lines)
VICX_S_YH       = 3             ; bits 0-1 Y 8-9, 2 on, 3 behind, 4-7 groups it belongs to
VICX_S_PAT      = 4             ; +4-+5 pattern address / 32
VICX_S_ATTR     = 6             ; bits 0-3 palette bank, 4 8-bit, 5 double width
VICX_S_HITS     = 7             ; bits 0-3 groups this sprite hits (0 = its own groups); 4-7 reserved

VICX_SW_8       = $00           ; width (in VICX_S_XH)
VICX_SW_16      = $04
VICX_SW_32      = $08
VICX_SW_64      = $0C
VICX_SH_8       = $00           ; height (in VICX_S_XH)
VICX_SH_16      = $10
VICX_SH_32      = $20
VICX_SH_64      = $30
VICX_S_FLIPX    = $40
VICX_S_FLIPY    = $80
VICX_S_ON       = $04           ; in VICX_S_YH
VICX_S_BEHIND   = $08
VICX_S_GROUP    = $10           ; multiply by the 4-bit group mask
VICX_S_8BIT     = $10           ; in VICX_S_ATTR
VICX_S_DOUBLE   = $20

; --- Kawari front-end (v2, CAP_FEAT bit 6; notes/v2-plan.md section 8) ---
; VIC-II Kawari's registers, at $D02F-$D03F only while the front-end is
; unlocked ("VIC2" at $D03F).  Names as in Kawari's REGISTERS.md.
KW_OP1_HI       = $D02F         ; maths operand 1 high / result bits 31-24
KW_OP1_LO       = $D030         ; operand 1 low / result bits 23-16
KW_OP2_HI       = $D031         ; operand 2 high / result bits 15-8
KW_OP2_LO       = $D032         ; operand 2 low / result bits 7-0
KW_OPER         = $D033         ; write: 0 UMULT 1 UDIV 2 SMULT 3 SDIV; read: bit 0 divide by zero
KW_SPI          = $D034         ; reads $20 here: flash and saves locked
KW_IDX_A        = $D035         ; port A index; DMA length low; blit pointer high
KW_IDX_B        = $D036         ; port B index; DMA length high; blit pointer low
KW_VMODE1       = $D037         ; bits 0-2 character base, 3 allow badlines, 4 hires, 5-7 mode
KW_VMODE2       = $D038         ; bits 0-3 matrix base, 4-7 colour base
KW_A_LO         = $D039         ; port A address
KW_A_HI         = $D03A
KW_A_VAL        = $D03B         ; port A data; with both ports in DMA: start an operation
KW_B_LO         = $D03C
KW_B_HI         = $D03D
KW_B_VAL        = $D03E
KW_FLAGS        = $D03F         ; VIDEO_MEM_FLAGS; while locked the "VIC2" key
KW_F_INC_A      = $01
KW_F_DEC_A      = $02
KW_F_INC_B      = $04
KW_F_DEC_B      = $08
KW_F_DMA        = $0F           ; both ports in DMA
KW_F_OVERLAY    = $20           ; port data reaches the overlay file
KW_F_RELOCK     = $80
KW_IRQ_DMA      = $10           ; $D019/$D01A bit 4, while unlocked
KW_OV_PALETTE   = $40           ; overlay: 16 x R, G, B, spare (6 bits)
KW_OV_VERSION   = $83           ; major, minor
KW_OV_CURSOR    = $85           ; cursor: VMEM address of the matrix cell
KW_OV_CAP       = $87
KW_OV_VARIANT   = $90

; --- Macros -------------------------------------------------------------

; Unlock VIC-X. Run with interrupts disabled so nothing writes in between.
.macro VICX_UNLOCK_SEQ
        lda #VICX_KEY1
        sta VICX_UNLOCK
        lda #VICX_KEY2
        sta VICX_UNLOCK
        lda #VICX_KEY3
        sta VICX_UNLOCK
.endmacro

; Unlock the Kawari front-end.
.macro KW_UNLOCK_SEQ
        lda #86
        sta KW_FLAGS
        lda #73
        sta KW_FLAGS
        lda #67
        sta KW_FLAGS
        lda #50
        sta KW_FLAGS
.endmacro

.macro VICX_LOCK_SEQ
        lda #VICX_RELOCK
        sta VICX_UNLOCK
.endmacro

; Set port 0 to a 18-bit address with a step code (VICX_STEP_* | VICX_STEP_BACK).
.macro VICX_P0_SET addr, step
        lda #<(addr)
        sta VICX_P0_ADDRL
        lda #>(addr)
        sta VICX_P0_ADDRM
        lda #(((addr) >> 16) & $03) | (step)
        sta VICX_P0_ADDRH
.endmacro

.endif
