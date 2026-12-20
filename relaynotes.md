# Relay notes: protocol version 4 (the address check)

**Done 2026-12-17** (notes/arena.md 6.10.2, `tests/relay_v4.py`): Arena
sends version 4 only. Two changes from the plan below, after review: in a
lobby a CHALLENGE does not send the HELLO at once (the next one, at most
half a second later, carries the cookie), and in the menu only the first
CHALLENGE of a question gives its try back. Still to do: a match on real
hardware against the hosted relay. The rest of this file is the plan as it
was given.

From the relay repo (github.com/NebulaSleuth/Relay, `docs/relay.md`
section 6.13), 2026-12-12. What Arena has to change to speak version 4.
Until then nothing breaks: the relay still serves version 3. The relay's
operator will turn on `--v4-only` once Arena and X-Racer ship version 4,
and from then on a version 3 HELLO, REGISTER or QUERY gets REFUSED 2.

## Why

UDP's sender address can be forged. With version 3, a request sent
"from" someone else made the relay answer them with more than was sent
(a 14-byte QUERY drew a 203-byte PAGE; a HELLO drew a LOBBY every half
second), and could register names or join lobbies in their name. In
version 4 the relay first checks that the sender really is at its
address: it answers a new sender with a short CHALLENGE holding a
cookie, and serves the request only when it comes back with that cookie.

## What changed on the wire

Every request that starts something gets an 8-byte COOKIE at its end
(`$00`s when there is none yet):

| Message | Version 3 (bytes, with the type) | Version 4 |
|---------|-----------------------------------|-----------|
| `H` HELLO | `H`, 3, GAME, NAME, GROUP, token: 26 | `H`, **4**, GAME, NAME, GROUP, token, **COOKIE**: 34 |
| `N` REGISTER | `N`, NAME: 9 | `N`, NAME, **COOKIE**: 17 |
| `Q` QUERY | `Q`, GAME, page, NAME: 14 | `Q`, GAME, page, NAME, **COOKIE**: 22 |

REGISTER and QUERY have no version byte: the relay tells the versions
apart by length, so the COOKIE field must always be there in version 4,
even as `$00`s.

New from the relay: **`C` CHALLENGE, COOKIE (8): 9 bytes.**

Everything else is as in version 3: INPUT, RESULT, BYE, WELCOME (now
with version 4 in its version byte), LOBBY, START, STEPS, DESYNC, END,
REFUSED, KEY, PAGE.

## The rule

1. Keep one 8-byte cookie in RAM, `$00`s at start (no need to save it to
   disk: it lasts one to two minutes).
2. Put it in the COOKIE field of every HELLO, REGISTER and QUERY.
3. Whenever a `C` comes (at any time before START: joining a lobby, after
   a match, asking for a name or a page), copy its 8 bytes (`rbuf + 3` to
   `rbuf + 10`, after the 2 length bytes and the `C`) into the cookie, and
   send the request again with it at once.

A CHALLENGE is the normal answer to the first request of a session, and
again after a minute or two, or after the relay restarted. It is never
an error. A player in a lobby or a match is not challenged (its HELLOs
and INPUTs go through). Expect at most one `C` per request; if a second
one comes, take that cookie too and go on as before.

## Where, in Arena's source

- **First, the buffers** (`src/arena_core.inc` about line 2495,
  `src/arena_menu.inc` about line 1519). They are too small for version 4
  and would overflow silently:
  - `cbuf: .res 32` holds a command: 4 bytes of UCI header and the
    message. A version 4 HELLO is 34 bytes, so 38 in `cbuf`. Make it
    `.res 48`.
  - `ask_buf: .res 16` holds a question: REGISTER is now 17 bytes, QUERY
    22. Make it `.res 24`.

- **`src/arena_core.inc`, `hello:`** (about line 2382): version 3 → 4,
  and 8 bytes for the cookie after the token:

  ```
  hello:      .byte "H", 4, "ARNA"        ; version 4: GAME, NAME, GROUP, token, COOKIE
              PADSTR ARENA_NAME, NAME_LEN
              PADSTR ARENA_GROUP, 4
              ARENA_TOKEN
  hello_cookie:
              .res 8, 0                   ; the latest CHALLENGE's cookie
  HELLO_LEN = * - hello                   ; 34
  ```

  `hello_cookie` can be the one cookie store for everything (REGISTER and
  QUERY copy it from there). `send_hello` needs no change: it sends
  `HELLO_LEN` bytes. Check that `cbuf` has room for 34 + 4 bytes.
  The menu writes NAME at `hello + 6`, GROUP at `hello + 14` and the token
  at `hello + 18`: those offsets stay.

- **The reply dispatch in `net_poll`** (the `cmp #'T'` / `'S'` / `'L'` /
  `'W'` / `'D'` / `'R'` / `'E'` chain, about line 1330): add `C` before the
  others, copying the cookie and making the next HELLO go out at once:

  ```
  :       cmp #'C'                        ; CHALLENGE: the address check
          bne :+
          ldx #7
  @c:     lda rbuf + 3,x
          sta hello_cookie,x
          dex
          bpl @c
          lda #25                         ; the HELLO again, at once
          sta nf_send
          rts
  ```

  (In a match no `C` comes; it is harmless there too.)

- **`src/arena_menu.inc`, REGISTER** (`name_ok` / `@new`, about line
  925): after the NAME, copy `hello_cookie` to `ask_buf + 9`, and set
  `ask_len` to `1 + NAME_LEN + 8` (17).

- **QUERY** (`ask_page`, about line 1041): after the NAME, copy
  `hello_cookie` to `ask_buf + 14`, and set `ask_len` to `6 + NAME_LEN +
  8` (22).

- **`send_ask`** (about line 983): just before it copies `ask_buf` into
  `cbuf`, put the latest cookie into the question's last 8 bytes, so a
  resent question always carries it:

  ```
  :       lda ask_len                     ; the cookie: ask_buf's last 8 bytes
          sec
          sbc #8
          tay
          ldx #0
  @ck:    lda hello_cookie,x
          sta ask_buf,y
          iny
          inx
          cpx #8
          bne @ck
          ldx ask_len                     ; (then as before: ask_buf into cbuf)
  ```

- **`menu_read`** (about line 1013): it drops anything but the answer
  asked for. Before that test, take a `C` while a question is out: keep
  the cookie and ask again at once. A CHALLENGE is not a failed try, so
  it gives back the try `send_ask` counted:

  ```
  menu_read:
          lda rbuf + 2
          cmp #'C'
          bne @ans
          lda ask_want
          beq @out                        ; (nothing asked)
          ldx #7
  @c:     lda rbuf + 3,x
          sta hello_cookie,x
          dex
          bpl @c
          dec ask_tries                   ; (not a failed try)
          lda #25                         ; asked again at once
          sta nf_send
          rts
  @ans:   cmp ask_want                    ; (as before)
  ```

- **`net_refused`**: REFUSED 2 (version) can now mean "the relay wants
  version 4". "THE RELAY SAID NO" is fine; a clearer message for reason 2
  ("UPDATE ARENA") would help players after the switch.

## Testing it

From the relay repo, on the PC:

    python relay.py --v4-only                       # refuses version 3
    python fakeplayer.py --relay 127.0.0.1:6465 --no-sums     # a version 4 player to play against

The relay's console shows each join with `v=4`, and a CHALLENGE before
it is normal. Check: QUICK MATCH and a group join (one short wait for the
CHALLENGE), a second match after the first (the cookie is likely stale
by then: a CHALLENGE, then the lobby), REGISTER a new name, the
leaderboard pages, and a relay restart while in the menu (the next
request gets a CHALLENGE and goes on). `python test_relay.py` in the relay
repo runs the same protocol against fake players.

## Also pending (ask the owner first)

- Done: `ARENA_RELAY` now defaults to `arena.nebulasleuth.com:6465`, and
  `VICX.RLY` (README, Running) overrides it without a new build.
