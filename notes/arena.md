# Arena: a networked multiplayer shooter for VIC-X v1

> Paths in this file are from when Arena lived in the VIC-X repository:
> `demos/` there is `src/` here (`demos/build.py arena` is `src/build.py`).
> The relay (`arena/`: `relay.py`, `protocol.py`, `fakeplayer.py`,
> `stats.py`, `games.json`, `test_relay.py`) is now its own repository,
> Relay (https://github.com/NebulaSleuth/Relay); run it from there.
> Other demos named here (`demos/bullets.s`) stay in VIC-X.

Design draft, 2026-12-06. Nothing is built yet. Working name "Arena"; the
game needs a name of its own (not a nod to an existing game).

2-4 players fly ships around a wrapping arena, each machine following its own
ship, over the network. It uses only v1 features, sized for the smallest
build (the TRX64-based Ultimate core: 64 sprites, 16 per line), so it runs on
VICE, the MiSTer and the Ultimates.

## 1. Network

### 1.1 What the Ultimate offers

The Ultimate Command Interface (`$DF1C-$DF1F`, the same registers
`demos/lib/uci.inc` uses) has a network target, `$03`. From the UCI
documentation (network target page at 1541u-documentation.readthedocs.io)
and, for the C64U's TRX64-based core, its source
(`TRX64-Ultimate-vicx/software/trx64u/uci/network_target.cc`, Gideon's
network target as the core carries it):

| Code | Command | Parameters | Reply |
|------|---------|------------|-------|
| `$01` | IDENTIFY | | ID string |
| `$02` | GET_INTERFACE_COUNT | | 1 byte |
| `$05` | GET_IPADDR | interface | IP, netmask, gateway (12 bytes) |
| `$07` | OPEN_TCP | port (LSB, MSB), host string, `$00` | socket handle |
| `$08` | OPEN_UDP | as OPEN_TCP | socket handle |
| `$09` | CLOSE_SOCKET | handle | |
| `$0A` | OPEN_UDP_LOCAL | remote port, local port, host | handle, local port |
| `$10` | READ_SOCKET | handle, length (LSB, MSB) | count (2 bytes), data |
| `$11` | WRITE_SOCKET | handle, data | count sent (2 bytes) |

- No command listens for or accepts connections, so a C64 cannot host and
  a relay is needed (section 1.2).
- READ_SOCKET with nothing waiting waits 40 ms (the socket's receive
  timeout, set at open), then answers `02,NO DATA: 11` with a count of
  `$FFFF`. A closed TCP connection answers `01,CONNECTION CLOSED BY HOST`.
- A read takes at most 1472 bytes (one UDP datagram); a reply block holds
  895, larger replies come in several blocks. A UDP read takes one
  datagram; a datagram larger than the read is cut, with
  `04,DATAGRAM TRUNCATED`.
- OPEN_UDP_LOCAL needs newer Ultimate firmware; the TRX64 core does not
  have it (`21,UNKNOWN COMMAND`). A UDP socket receives only from its
  remote host and port.
- On the TRX64 core the interface is off by default: its setting "Command
  Interface (UCI)" (category Ultimate) must be Enabled, and it is off while
  a cartridge is in the port. The game has to say so when `$DF1D` does not
  read `$C9`.

### 1.1.1 Measured (M0, 2026-12-07)

`tests/hw/net_probe.s` and `run_net_probe.py`, on the C64U (TRX64 VIC-X core
0.1.2-eth, NTSC, Ethernet), against an echo server on a PC on the same LAN:

| What | Result |
|------|--------|
| ID, IDENTIFY, interfaces, address | `$C9`, "ULTIMATE-II NETWORK INTERFACE V1.0", 2, the board's address |
| OPEN_TCP, OPEN_UDP, CLOSE | OK |
| READ with nothing there | 40.2 ms, `02,NO DATA: 11` |
| WRITE of 2 bytes | 0.83-2.22 ms, median 1.03 |
| TCP round trip, 2 bytes (WRITE, then READ) | 32 of 32, 2.0-3.4 ms, median 2.4, one READ each |
| UDP round trip, 2 bytes | 32 of 32, 2.0-7.6 ms, median 2.3, one READ each |
| TCP, 200 bytes out and back | all right, 23.9 ms |
| OPEN_UDP_LOCAL | `21,UNKNOWN COMMAND` |

What it means for the game:

- A step's traffic (one WRITE, one READ with data waiting) costs about
  2 ms of a 20 ms PAL frame. The network is not the bottleneck on a LAN.
- A READ must never be issued when nothing may have arrived and the CPU
  waits for it: 40 ms is two frames. Either read only after the relay's
  packet is due, or start the READ and leave it running while the frame is
  drawn, collecting the reply in a later frame. The core's UCI holds the
  CPU only on a program's explicit freeze request (`uci_unit.vhd`), so the
  CPU should keep running while a command is busy; the probe waits on the
  busy bit and does not show this. Check it (M0b).
- The Ultimate 64 Elite (192.168.1.151, firmware 3.15a, core 1.50),
  2026-12-07: works as on the C64U once no cartridge is selected. TCP
  and UDP 32/32 echoes, round trips 2.0-2.2 ms median, WRITE 1.0 ms, an
  empty READ 37 ms. OPEN_UDP_LOCAL is unknown here too.
- The Elite had the Epyx FastLoad cartridge selected, and with it the
  command interface vanishes about 2 s after a program starts: the ID
  register at $DF1C reads $00 instead of $C9 and every command after
  that "fails" (the first probe run: reads in 0.35 ms with the error bit,
  WRITEs that never arrive). `tests/hw/net_diag.s` (run by
  `run_net_diag.py`, which logs the control register through each
  handshake) showed it: everything works for the first ~2 s, a READ
  after a 1.5 s pause gets no answer, and after a 4 s wait at start the
  ID is already $00. The Epyx cartridge's ROM sits in I/O2 ($DF00-$DFFF,
  where UCI is) and switches off by a timer (`epyx_timer` in the
  firmware's `slot_slave.vhd`). With Cartridge set to none (live, not
  saved, put back afterwards), all of it works. So: a networked program
  on an Ultimate needs no cartridge selected (or one that leaves I/O2
  alone), and should check the ID register before it trusts UCI.
- Not measured yet: a PAL machine, and Wi-Fi. A PC's firewall must let the relay's ports in
  (the first runs failed with `11,ERROR ON CONNECT` until it did).

### 1.2 Topology: a relay server

A small Python relay (`arena/relay.py`) runs on a PC. Every C64 sends to it
over UDP, so there is no port forwarding and no NAT trouble. UDP rather
than TCP: a READ takes one datagram, which is one message, and a lost
packet only delays a step, where TCP would hold back every later one until
it is resent. The relay also logs the session and writes a replay. Direct
UDP between two Ultimates (OPEN_UDP_LOCAL) is not possible on the TRX64
core.

### 1.3 Lockstep, with the relay as the clock

- The game runs 25 steps a second (one every 40 ms, every second PAL frame).
- Each step, each C64 sends its joystick byte and the first step it does
  not hold yet (INPUT, section 1.6).
- At each tick the relay makes the next step from every player's most
  recent input. A late input just lands in a later step, so one slow
  player never stalls the others, and the relay's step is final, so
  everyone stays in step.
- Each tick a player gets every step from the one it asks for to the
  newest (at most 16 a packet), so a lost packet costs a late step, not a
  hole.
- Each C64 runs a step when its packet arrives, with 1-2 steps buffered
  against jitter. The relay sets the pace, so PAL and NTSC machines can
  play together.
- About once a second each machine sends a checksum of its game state; a
  mismatch means two machines drifted apart (a determinism bug).
- At the start the relay hands out player slots and the random seed.

Bandwidth is tiny: 8 bytes a step up and 9 down when nothing was lost,
about 200 and 225 bytes a second at 25 steps, plus UDP/IP headers.

### 1.4 Determinism

Everything that affects the game must give the same result on every
machine:

- Fixed-point integer maths only, one shared random generator seeded by the
  relay.
- **Hits are checked in software (boxes), never from the hardware collision
  list.** Each machine's camera follows its own ship, so each draws, and
  only reports collisions for, the sprites on its own screen, and the
  per-line sprite limit can drop different sprites on different machines.
  Hardware collisions may drive effects that change nothing in the game
  (screen shake, sparks).
- Nothing in the game logic depends on frame timing, raster position, the
  frame rate or the machine (PAL/NTSC, sprite count).

### 1.5 Development without hardware

The tests and demos run in headless VICE, and the VICE fork has no UCI
networking. Two ways:

- **Add the network target to vice-vicx (preferred):** the same game code
  runs everywhere, and scripted multi-instance tests become possible.
- **An RS-232 layer:** the game talks through `net_send`/`net_poll`, over
  UCI on an Ultimate and an emulated RS-232 cartridge in VICE (which can
  connect it to a TCP port) and on the MiSTer.

Not decided yet.

### 1.6 The protocol (M1)

`arena/protocol.py` has the encoding. UDP, one message per datagram,
little-endian, the first byte an ASCII letter. Steps are counted from 0 at
START and sent as their low 16 bits; each side takes the nearest step with
those bits.

| | Message | Bytes after the type |
|-|---------|----------------------|
| C64 to relay | `H` HELLO | version (1), name (8, padded with `$00`) |
| | `I` INPUT | next step wanted (2), joystick (1), checksum's step (2, `$FFFF` none), checksum (2) |
| | `B` BYE | |
| relay to C64 | `W` WELCOME | version, slot (0-3), max players |
| | `R` REFUSED | reason: 1 full, 2 version, 3 game running |
| | `L` LOBBY | players present (mask), players needed |
| | `S` START | seed (4), players (mask), step rate (Hz), input delay (steps), your slot |
| | `T` STEPS | first step (2), count (1), players (1), then count x players joystick bytes |
| | `D` DESYNC | step (2), slots whose checksum differs from the majority (mask) |
| | `E` END | reason: 1 relay stopped, 2 round over |

- **Joining:** a C64 sends HELLO until WELCOME (or START) comes. When the
  relay has `--players`, it sends START, and resends it each tick to a
  player until that player's first INPUT arrives.
- **Joystick byte:** bits 0-4 up, down, left, right, fire; bit 7 is never
  set by a player, so `$FF` (ABSENT) can mean "this player has left".
- **Leaving:** a player silent for `--drop` seconds (3), or one that sends
  BYE, is ABSENT from the next step on. Every machine sees the leave at the
  same step, as part of the step data.
- **Checksums:** a C64 reports the checksum after every 25th step (steps
  0, 25, 50, ...) in each INPUT until the next one. When every player
  present at that step has reported, the relay compares them, and on a
  difference logs it and sends DESYNC.
- **Logs:** `arena/logs/arena-<time>.log` (JSON lines: joins, start,
  leaves, desyncs, a line per player at the end with how far behind it ever
  was and its packet counts) and `.replay` (the START values, then each
  step's row in hex).
- **Windows:** a datagram to a player whose socket has gone (a C64 that
  reset) comes back as "port unreachable", Windows reports that on the
  relay's socket, and Python's Windows event loop then stops reading it.
  The relay turns that report off (`SIO_UDP_CONNRESET`); without it, one
  player leaving left the relay deaf to the others (found by the leave
  test).

### 1.7 Tested (M1, 2026-12-07)

`arena/test_relay.py` runs the relay and `arena/fakeplayer.py` players
(the same protocol, with a 16-bit stand-in for the game's step) over UDP on
this PC at 200 steps a second, with packets dropped both ways and delayed:

| Test | Players, steps | Loss, jitter | Checks | Result |
|------|----------------|--------------|--------|--------|
| two_clean | 2, 1000 | none | every player applied exactly the relay's steps; checksums agree; no desync | pass |
| two_lossy | 2, 1000 | 10 %, 20 ms | the same | pass |
| four_lossy | 4, 1000 | 20 %, 30 ms | the same | pass |
| desync_found | 3, 600 | 5 % | one player changes its state at step 300: DESYNC at step 300 naming slot 1, players told | pass |
| leave | 3, 800 | 5 % | one player stops at step 300: ABSENT from one step on for good, the others stay in step | pass |

Also run as separate processes at the real 25 steps a second (relay and two
`fakeplayer.py`, 10 % loss, 250 steps): both applied all 250 steps with
the same checksum, and the relay's log showed neither more than 4 steps
behind. Not yet run with a real C64 (that needs the game's network code,
M3).

## 2. World and graphics

- **World:** a 64x64 map of 16x16 tiles, 1024x1024 pixels. Sprite X and Y
  wrap at 1024 too, so a sprite's screen position is its world position
  minus the camera in 10 bits, and the arena wraps on every side, sprites
  included, at no cost.
- **Layer 1:** a slow-scrolling nebula or starfield, the back of the
  parallax.
- **Layer 0:** the arena: walls, asteroids and bumpers that block shots,
  with transparent tiles showing the nebula through.
- **Window:** 320x200 to start; the wide window is an option later.
- **HUD:** a line of VIC-II text in front: scores, connection delay, time
  left.
- **Updates:** as in `demos/bullets.s`, the CPU builds the sprite table in
  C64 RAM during a frame and DMA copies it to VRAM after the display window;
  both layers' scroll registers are set at the same time.

Sprite budget (64 entries, 16 per line):

| Use | Sprites |
|-----|---------|
| 4 ships, 24x24, 16 headings from 5 images plus flips | 4 |
| Bullets, 8 per player | 32 |
| Explosions and power-ups | about 12 |
| Edge arrows pointing at off-screen players | 3 |
| Spare | about 13 |

### 2.1 Built (M2, 2026-12-07)

`demos/arena.s`, built by `demos/build.py arena` like the demos (REU
image, disk image with its loader, `--check`). The art is drawn by
`tools/gen_arena.py` (needs Pillow; its PNGs and `arena.json` are
committed in `demos/art/`); `build.py` recolours the ship's trim into the
four players' palette banks and writes the solid map and the per-heading
tables.

- **VRAM:** star tiles 24 KB (768 4-bit 8x8 tiles, the 512x512 field built
  from repeated stamps so it fits under the 1024-tile limit), arena tiles
  4.3 KB (17 tiles), two 8 KB maps, sprites 4.7 KB: 55 KB of XRAM in all.
- **Palette:** 0-15 the VIC-II's, bank 1 the stars, banks 2-5 the ships
  (the same pixels in four colours), 6 bullets, 7 explosions, 128-255 the
  arena.
- **Sprites:** 40 entries (ships, explosions, 32 bullets), so a 64-sprite
  build has room; off-screen ones are switched off, which keeps them out
  of the per-line count.
- **Step:** 25 a second, every second frame; all state in one block
  (`state_start`-`state_end`, 362 bytes), cleared at start, with
  `state_sum` over it. Bots fill the slots without a player; in M3 the
  relay's bytes replace the joystick and the bots.
- **Display:** the frame after a step draws the ships halfway between
  their old and new positions, so 25 steps look like 50 frames.
- **Score line:** text rows 0-1, through a raster interrupt (the layers
  and sprites off above line 65).

Checked in headless VICE: 50 frames a second (the demo's own FPS readout)
with four ships and the bots' bullets. Built with
`VICX_DEMO_DEFS="AUTOPLAY SEED=$1234"` (all four slots bots, a fixed seed),
PAL and NTSC show the same checksum at step 1500 (FC48 with the first,
stick-direction controls; the rotate-and-thrust controls change it), though NTSC runs
the steps at 30 a second: the step depends on nothing but its state and
inputs. That check found one bug: the state was not cleared at start,
and RAM after power-on differs between machines.

On the C64U (TRX64 VIC-X core 0.1.2-eth, NTSC, REU 16 MB; 2026-12-07):
`reu.load` of arena.reu and `run_prg`, then read over REST for 20 s. The
score line showed FPS 60 (every NTSC frame drawn), the steps ran at 30 a
second, the bots flew, scored and respawned. The game's VIC-X picture
cannot be captured over the network (the core has no video stream), so
how it looks is for the TV.

NTSC runs the steps a fifth faster than PAL (every second frame), so ships,
bullets and the round clock are faster there. In M3 the relay sets the
step rate, which ends that.

Not checked yet: playing it with a joystick (headless VICE has none), the
MiSTer, and the 16-sprites-a-line limit of the TRX64 core with many
bullets on a line. No sound yet.

### 2.2 M3 on the C64U (2026-12-07)

The NET build (`VICX_DEMO_DEFS=NET`) on the C64U, UCI switched on live
(not saved, off again afterwards), against `relay.py --players 2 --steps
1500` and `fakeplayer.py --no-sums` on the PC, over the LAN:

- The C64U joined, started on the relay's START and played all 1500
  steps at 25 a second, the display at 60 fps throughout. It held every
  step, was at most 4 steps behind the relay, and sent a checksum every
  25 steps (60 in all).
- The REPLAY build of that session (`ARENA_REPLAY=<log>.replay
  ARENA_SLOT=1`) in VICE says "REPLAY OK, SUMS 003C" on PAL and on NTSC:
  every checksum the C64U reported matches VICE's. With one logged
  checksum altered (step 700), it says "REPLAY DIFFERS AT 02BC".

Two bugs found on the way:

- `game_clear` cleared whole pages, 512 bytes for a 366-byte state, so
  on START it also wiped the network's variables after the state: the
  socket's handle became 0 and every WRITE failed ("12,SEND ERROR"), and
  the relay dropped the C64U after 3 s. It now clears exactly the state.
- OPEN_UDP as the first command answered "21,UNKNOWN COMMAND" on every
  try, after a reset by `run_prg`; it worked when the M0 probe, which
  sends IDENTIFY first, had run just before. The NET build now sends
  IDENTIFY before OPEN_UDP and opens with up to three tries; with that it
  joined at once. Why the first command fails is not known yet (a stale
  byte in the command buffer would fit: target 3, command 3 is unknown).

Still to do for M3: two C64s with VIC-X and UCI in one game. The C64U is
the only such machine (the Elite has no VIC-X, the MiSTer and VICE no
UCI), so the second needs UCI networking in the VICE fork or a VIC-X
core on the Elite.

### 2.3 The stock C64 version and the launcher (2026-12-07)

So a machine without VIC-X (the Elite) can play the C64U, the game is
split from its display:

- `demos/arena_core.inc`: everything that decides the game (state, step,
  bots, checksum, network, replay, score line). The display file gives it
  `SOLID_RAM`, `HUD_SCR` and, for REPLAY, `REPLAY_RAM` and `REPLAY_LOAD`.
- `demos/arena.s`: the VIC-X display, unchanged in behaviour (AUTOPLAY
  checksum 69FE at step 1500, the C64U session's replay OK).
- `demos/arena64.s`: the VIC-II display, built by `demos/arena64_build.py`
  into `build/arena64/arena64.prg` (17 KB, no REU). VIC bank 2: the score
  line's screen at $8000 in the ROM font, two playfield screens at
  $8400/$8800 (double-buffered), multicolour characters at $A000 (2x2 per
  16-pixel cell, 195 cell types, 118 characters, colours from a best fit:
  black, dark grey, grey, yellow), 16 ship headings as multicolour sprites
  and 4 explosion frames at $A800, the solid map at $9000 under the ROM's
  image. A raster interrupt switches to the playfield late in line 66
  (yscroll there is the vertical fine scroll; the lines before the first
  character row show the idle byte, black) and back at line 251. A
  camera move by one character copies the shown screen into the other
  shifted (one 920-byte copy) and draws the new row and column; a jump
  redraws it all. Bullets are characters (2x2 pixels, 16 positions),
  drawn into the screen to show and taken off before the next frame.
  Codes $00-$3F are blank: the score line's last pixel row is drawn with
  the playfield's characters.
- Checked in VICE: AUTOPLAY gives SUM 69FE at step 1500 on PAL (50 fps)
  and NTSC (60 fps), the same as the VIC-X build; the REPLAY build of the
  C64U's networked session (2.2) says "REPLAY OK, SUMS 003C": the stock
  version agrees with every checksum the VIC-X C64U reported. One bug on
  the way: `bullets_off` lost its count to `screen_of` (which uses X) and
  restored 255 "bullets" through garbage pointers, over the program.
- `demos/arena_boot.s`, ARENA: unlocks VIC-X and reads $D040-$D041 ("VX";
  on a stock VIC-II they mirror sprite 0's position, set to 0 first),
  then loads and runs ARENA-X or ARENA-64 from the same drive.
  `arena64_build.py --disk` writes `build/arena-both.d64`: ARENA, ARENA-X,
  ARENA.DAT, ARENA-64, all with the same VICX_DEMO_DEFS (NET for a network
  disk). In VICE the disk starts ARENA-64 on a stock C64 and ARENA-X (which
  then loads its data) with VIC-X.

### 2.4 M3: the C64U against the Elite (2026-12-07)

The C64U running the VIC-X NET build (UCI on, live) and the Elite running
the stock NET build (Cartridge set to none, live; Epyx FastLoad put back
after), through `relay.py --players 2 --steps 3000` on this PC. The Elite
joined first (player 1), the C64U second; the relay started them together.
Both played all 3000 steps (2 minutes) at 60 fps, the step counters within
two steps of each other at every look, the same clock and the same kill on
both score lines. The relay got 120 checksums from each, every pair equal:
0 desyncs. Each was at most 3-4 steps behind the relay. At step 3000 the
relay ended the game; the Elite showed "THE RELAY ENDED THE GAME", the
C64U stopped at step 3000 without the message: its END datagram was
lost, and END was sent once. The relay now sends it 10 times, 0.2 s apart
(`END_REPEATS`, `END_EVERY`), and the tests check that every player that
stayed got it (with 20% loss a single END missed one of four players
more than half the time). The desync and leave tests also take each
player's slot from the relay now; they assumed P1 got slot 1, but slots go
in the order HELLOs arrive, and once in a while they arrived out of order.

## 3. Gameplay (first version)

- 2-4 players, deathmatch: first to 10 kills, or 3 minutes.
- Joystick: left and right turn the ship (16 headings: a tap turns one
  at once, holding turns one every TURN_STEPS = 2 steps, a full turn in
  1.3 s; one a step was too fast on the C64U), up thrusts where it points, down brakes (four
  times the drag), fire shoots the way the ship faces. The first version
  flew towards the stick's direction; on the C64U that felt wrong
  (2026-12-07), so it is rotate-and-thrust now. Bots still pick a stick
  direction and turn it into these controls. Holding fire to charge a
  stronger shot: not yet.
- Collisions (fixed 2026-12-07 after play on the C64U): a ship tests nine
  points against the solid map, its corners, edge middles and centre
  (BODY_R 9 px); with the corners alone, 18 px apart, it flew through
  one-cell (16 px) rocks. A bullet hits within HIT_R = 12 px on each axis
  (was 10; the ship is drawn about 28 px across, so bullets crossed its
  wings). With these, the AUTOPLAY checksum at step 1500 is 69FE on PAL
  and NTSC. Since M5 counts deaths in the game state, it is D77F (both
  versions; recordings made before M5 no longer replay).
- Respawn at the spawn point farthest from the other players.
- Power-ups (spread shot, shield, speed), placed from the shared seed.

## 4. Milestones

| | What | Done when |
|-|------|-----------|
| M0 | `tests/hw/net_probe.s`: open, write, read and time TCP and UDP sockets against a Python echo server | works on the C64U and on the Elite with no cartridge selected (section 1.1.1) |
| M0b | The CPU's freedom while a READ waits: start one, count loop passes until it ends | |
| M1 | The relay in Python: slots, seed, step packets, checksums, logging, a scripted fake player | done: `arena/`, section 1.7 |
| M2 | Single-player arena: scrolling, ships, bullets, software hits, HUD | done: VICE and the C64U (section 2.1); joystick play still to try |
| M3 | Two players in lockstep on a LAN | done: the C64U (VIC-X) against the Elite (stock C64 version), 3000 steps, 0 desyncs (2.4); before that the C64U against a scripted PC player through the relay, 1500 steps, every checksum matching VICE (section 2.2); C64U against a second C64 still to do |
| M4 | The lobby server on the LAN: quick match and groups, names in the lobby, the 20 s countdown, results (section 6) | done: 11 relay tests; the C64U and the Elite through lobby, countdown, a round, results and back, twice (6.9) |
| M5 | Names with tokens, statistics, the leaderboard; the relay for more than one game (section 6) | done: 16 relay tests; the C64U and the Elite as registered players, two matches recorded; a tie is a draw (6.10) |
| M6 | The menus on both versions: QUICK MATCH, JOIN GROUP, PRACTICE, LEADERBOARD, NAME, INFORMATION; name entry; ARENA.CFG (section 6) | |
| M7 | The relay hardened for an open server: the address check, limits per address, name rules, statistics that resist farming, admin commands (section 6.11) | |
| M8 | The relay public: the VM on this PC, the UDP 6465 port forward, the games built for `arena.nebulasleuth.com`, the input delay set from each player's round trip (6.1, 6.7) | |

## 5. Open decisions

- Target 2 or 4 players (planned for 4, tested with 2).
- The VICE path (section 1.5).
- A name.

## 6. Online play (design, 2026-12-08)

Decided with the user: the relay on a cloud VPS; a match is one round;
a name is protected by a token saved on disk; players meet by QUICK MATCH
or a group code.

### 6.1 The host

Changed 2026-12-08: the relay runs in a VM on the user's PC, reached from
the internet through a port forward on the router (UDP 6465 to the VM);
`nebulasleuth.com` already points at that network. (Checked 2026-12-08: the domain's DNS is at GoDaddy; `www` is a CNAME
for `nebulasleuth.dyndns-ip.com`, a Dyn dynamic host that matched the
network's public address; the bare domain points at GoDaddy's forwarding.)
The relay gets a name of its own, `arena.nebulasleuth.com`, a CNAME for
the same Dyn host so it follows the address, and the games carry that name, not an
address and not `www`: OPEN_UDP takes a name and the Ultimate looks it up
each time a game connects (`gethostbyname_r` in `network_target.cc`). To
move the relay later (a cloud VM, another machine), copy the relay and its
statistics database there and point that one DNS record at the new
address: no disk changes, and the web site is not affected. In the VM the
relay runs as a service, Python 3 as now, one process for every lobby and
game; statistics in SQLite beside it. UDP from a player behind a home
router works without forwarding on the player's side: the C64 sends first
and the replies come back the same way.

### 6.2 Names and tokens

A name is 1-8 characters, A-Z, 0-9 and "-". The first time a name is used
the C64 asks the server to register it; the server answers with an 8-byte
random token (or "taken"). The game saves name and token to `ARENA.CFG` on
its own disk and sends both in every HELLO after; the server keeps a hash
of the token, never the token. If the disk cannot be written (protected,
or an image the Ultimate will not write), the player plays as a guest:
the game says so, and no statistics are kept. No other personal data.

### 6.3 Finding a match

- QUICK MATCH: the first public lobby that has room and has not started,
  else a new one.
- JOIN GROUP: a 4-character code; the first player to use it opens a
  private lobby under it, friends join with the same code.
- In a lobby every player sees the group (or PUBLIC), the names present
  and the state: WAITING FOR PLAYERS with one; when a second arrives a
  20-second countdown starts for all, more can join up to four; at 0 (or
  as soon as four are in) the game starts. The countdown does not restart
  for a third or fourth player. A player who leaves the lobby frees the
  place; with one player left the countdown stops.
- A player who arrives while a lobby plays gets another lobby (QUICK
  MATCH) or waits in the group's queue for the next match.

### 6.4 The match and its result

One round, as the game plays it now: first to 10 kills or 3 minutes. Then
each C64 sends RESULT: every slot's kills and deaths, the winner and the
final checksum. The players are in lockstep and their checksums have been
compared every 25 steps, so the results agree; the server records a
match when the players still in it agree, and records nothing when they
do not (and logs it). A player who leaves during the match gets the match
and its deaths, not a win. After the round: a results screen with the
names, then back to the lobby (same group or a new quick match).

The game state needs deaths per slot (only kills are kept now); adding
them changes the checksums, which is fine: both versions share the core.

### 6.5 Statistics and the leaderboard

Per name: matches, wins, kills, deaths, time played, first and last
played. The leaderboard ranks by wins, then kills; the C64 asks for a page
of 10 and gets one datagram (rank, name, wins, kills, matches, under 250
bytes) plus its own line. A web page from the same database is optional.

### 6.6 On the C64: the menus

As in the racer and shooter: a framed menu over the game playing itself
(bots), joystick up and down, fire to choose:

- QUICK MATCH, JOIN GROUP (enter the code), PRACTICE (against bots, no
  network), LEADERBOARD (pages), NAME (enter or change; a letter picker
  for the joystick, the keyboard too), INFORMATION (controls, the server).
- Then the lobby screen (group, names, countdown), the game, the results
  screen, the lobby again.

Both versions get the same menus; the text and logic go into the shared
core, each display draws the frame its own way. Without the command
interface (or with Epyx FastLoad selected on an Ultimate, section 1.1.1)
the network entries say why and PRACTICE still works.

### 6.7 Over the internet

- The input delay (now a fixed 2 steps, 80 ms) follows the players: the
  server measures each one's round trip from its INPUTs and sets the
  delay for the match from the slowest, up to 8 steps (320 ms).
- Loss is handled as now (steps resent until acknowledged).
- The server checks every datagram's size and fields, limits datagrams per
  address, accepts names only from the allowed characters, and drops
  lobbies and games that go silent.

### 6.8 Protocol version 2

New or changed: HELLO (version 2, name, token, QUICK or a group code);
REGISTER and its answer (token or TAKEN); LOBBY (group, names, state,
seconds left); START (adds the names and the delay); RESULT (per slot
kills and deaths, winner, checksum); LEADERBOARD request and page. The
step and checksum messages stay as they are.

### 6.9 M4 built (2026-12-08)

- `arena/protocol.py` version 2 (6.8, without REGISTER and LEADERBOARD:
  M5). `arena/relay.py` is now the lobby server: lobbies keyed by group
  ("" public), the countdown from the second player (`--countdown`, 20 s;
  not restarted by a third or fourth; four start at once; under two it
  stops), and each match a `Game` (the lockstep of M1-M3) on the same
  socket. A match ends when the players' RESULTs agree (END 2), when they
  differ (END 3, logged), after 4 minutes (END 4), or when everyone has
  left. Then the players' next HELLO takes them to a lobby. A server log
  (`arena-<time>-server.log`) and per game a log and replay
  (`arena-<time>-g<n>.log/.replay`, the format build.py's REPLAY reads).
- `arena/fakeplayer.py`: group, RESULT at a step, several matches.
  `arena/test_relay.py`: the five lockstep tests through a lobby, and
  countdown, groups, lobby_leave, result_ends, rejoin, late_joiner: 11 of
  11 pass.
- The C64 (both versions, `arena_core.inc`): HELLO version 2 with the
  name and group from the build (`ARENA_NAME`, `ARENA_GROUP`, until M6's
  menus ask); in a lobby the score line lists the names in the players'
  colours and row 1 says WAITING FOR PLAYERS or STARTING IN nn, and PUBLIC
  or the group; when the round ends it keeps the step, winner and kills and
  sends RESULT between its INPUTs until END; then 5 s of results (the names
  with their kills, "<name> WINS!"), and a new lobby with a fresh HELLO on
  the same socket. `ROUND_MIN` can be set by a build (1 for tests).
- On hardware: the Elite (ARENA-64 "ELITE") and the C64U (ARENA-X "C64U"),
  one-minute rounds, quick match. Lobby with both names, the countdown,
  1500 steps in lockstep (0 desyncs), both RESULTs equal, END, "ELITE
  WINS!" with both kills, both back in a new lobby and counting down, the
  next match started. Restarting both machines in the middle of a match:
  the server dropped them as silent and closed the game. Fixed on the way:
  a WELCOME (the answer to every HELLO) wrote over the countdown; the
  lobby's names stayed on the score line in the game; `dec2` uses t1,
  which held the results' column.

### 6.10 M5 built: names, statistics, more than one game (2026-12-08)

- Protocol version 3 (`arena/protocol.py`). HELLO is "H", version,
  a 4-character game code ("ARNA" for the arena), NAME (8), GROUP (4) and
  TOKEN (8). RESULT carries the step, the winner and two counts per player
  (for the arena kills and deaths). New: REGISTER "N" NAME, answered with
  KEY "K" status (0 ok, 1 taken, 2 bad name) and token; QUERY "Q" game,
  page, NAME, answered with PAGE "P" page, total, count, rows of 18 bytes
  and the asker's own row. REFUSED 5 is a taken name, 6 an unknown game.
- The relay hosts any game listed in `arena/games.json`: player count,
  step rate, input delay, countdown, longest match, the names of its two
  counts and how its leaderboard ranks (the arena: wins, then kills, then
  fewest deaths). Lobbies are keyed by game and group, so games never
  meet. A game qualifies if it plays in lockstep with one input byte per
  player per step. The command-line `--countdown`, `--rate` and `--delay`
  override every game's setting (tests).
- `arena/stats.py`: SQLite (`--db`, default `arena/arena.db`, not in git).
  A name is registered once, for all games, and gets a random 8-byte
  token; the server keeps its SHA-256. A HELLO with a registered name and
  without its token is refused (the C64 shows THE NAME IS TAKEN); a name
  nobody registered plays as a guest and is not recorded. Each agreed
  match is recorded for its registered players: the two counts, the win,
  the steps played. `python arena/stats.py board [GAME] [PAGE]`, `show
  NAME`, `register NAME`.
- Tests: stats, taken, two_games, unknown_game; 15 of 15 pass (16 with draw, below).
- The C64 counts deaths (`s_deaths`) and sends them in RESULT. Until M6
  the name, group and token come from the build (`ARENA_NAME`,
  `ARENA_GROUP`, `ARENA_TOKEN` as 16 hex digits).
- On hardware: "ELITE" and "C64U" registered, built with their tokens,
  one-minute rounds. Both joined as registered players, two matches of
  1502 steps with 0 desyncs, both recorded; the board then showed each
  with 2 matches and 1 win.
- Found on hardware and fixed: in a tie (both 0 kills) the game named the
  first slot the winner ("ELITE WINS!") and the relay recorded a win.
  Now `winner` gives $FF when the most kills are shared; the results say
  DRAW! (and the HUD without a network DRAW!), RESULT carries winner 255,
  and the relay records the match with no win. Test draw (16 of 16 pass);
  the fake players pick the winner the same way. The checksum is still
  D77F (the winner is not game state). DRAW! checked in VICE on the VIC-X
  version; the stock version runs the same code.

### 6.10.1 RENAME, X-Racer, a lobby rejoin (2026-12-12)

Asked for by the X-Racer session (racer commit 6d0c5b8 sends RENAME).

- RENAME: a new name renames the profile when the new name is free,
  instead of registering a second one. On the wire it is REGISTER "N"
  with 24 bytes: new NAME (8), old NAME (8), the old name's token (8);
  the 8-byte form is still a plain REGISTER. The relay answers:
  - the token already the new name's: KEY 0 with it (a repeat whose KEY
    was lost; answered before the one-a-second limit);
  - the token the old name's, the new name taken: KEY 1;
  - the token the old name's, the new name free: the player and its
    results take the new name in one transaction, KEY 0 with the same
    token (its hash is unchanged), logged as event=rename;
  - the old name not registered, or not this token's: a plain REGISTER of
    the new name; a bad new name: KEY 2.
  `matches.detail` (the JSON of who played) keeps the old name. A match
  that ends after its player renamed is recorded under the old name.
- `games.json`: "RACR", X-Racer, 2-4 players, 25 steps a second, input
  delay 1, a 10 s countdown, up to 6 minutes. Its counts are POINTS
  (10/6/4/3 by place) and PODIUMS; the board ranks by points, then wins,
  then fewest matches.
- Fixed: a lobby player dropped as silent stayed in the relay's address
  table, so its next HELLO crashed the handler and it could never join
  again from that address. A player who leaves a lobby for any reason now
  leaves the table too.
- Tests rename and lobby_rejoin (lobby_rejoin fails without the fix);
  18 of 18 pass.

### 6.10.2 Protocol version 4 on the C64 (2026-12-17)

The relay's address check (Relay repo, `docs/relay.md` 6.13; the cause is
6.11 item 1 below) needs the games to carry a cookie. Arena now speaks
version 4 only, as `relaynotes.md` describes:

- HELLO is version 4 and 34 bytes: `hello_cookie` (8) after the token is
  the one cookie store. `send_ask` copies it into the last 8 bytes of
  every REGISTER (17 bytes) and QUERY (22), so a resent question always
  carries the latest. `cbuf` is 48 bytes and `ask_buf` 24.
- A CHALLENGE is taken only whole: 9 bytes (`take_cookie`, carry set for
  anything else, which is ignored).
- In a lobby (`on_read`) a CHALLENGE only keeps the cookie: the next HELLO,
  at most half a second later, carries it. Sending at once would let a
  stream of Cs (forged, or a NAT whose port keeps changing) make the C64
  send as fast as they come.
- In the menu (`menu_read`) the first CHALLENGE of a question gives back
  the try it cost and asks again at once (`ask_chal`, cleared by
  `ask_start`); later ones keep the cookie and wait for the next try, so
  ASK_TRIES still ends a question that is challenged forever.
- REFUSED 2 (the version) shows UPDATE ARENA, in a lobby and, while
  REGISTER or QUERY is out, in the menu (before, a REFUSED to a question
  was dropped and ended in THE RELAY DOES NOT ANSWER).

Review (`/dev:mirrored-review`, 2026-12-17): the cap and the whole-only
CHALLENGE came from it, and the test below was widened to cover them.

Tested without a board: `tests/relay_v4.py` runs the MENU build of the
stock version in the Relay repo's 6502 simulator against a relay started
with `--v4-only`. HELLO (`send_hello`), QUERY (`ask_page`) and REGISTER
(`name_ok`), each from a new address with no cookie, get a CHALLENGE, then
a WELCOME, a PAGE and a KEY. Also: a 1-byte CHALLENGE is ignored, a second
CHALLENGE to one question gives no try back, and REFUSED 2 shows UPDATE
ARENA in a lobby and in the menu. Not tried: the NET-only build (its
REFUSED goes to `net_fail`), the VIC-X version (built from the same
`arena_core.inc` and `arena_menu.inc`, not run), and the C64U or the Elite.

### 6.11 Hardening for an open relay (planned, M7)

Anyone may use the relay: no sign-up beyond a name, no allow-list. What
it must stop, most important first.

1. Being used against others (reflection). UDP's sender address can be
   forged, so a request sent "from" a victim makes the relay answer the
   victim. Today the answers are larger than the requests and repeat:
   QUERY is 14 bytes and its PAGE 203 (14 times); a HELLO (26) gets a
   WELCOME and a 40-byte LOBBY every second until the address goes
   silent; two forged HELLOs from one victim's ports even start a game
   that streams STEPS at 25 a second until the drop (3 s). The fix is an
   address check before anything larger than the request: to a new
   address the relay answers only a short CHALLENGE "C" with a cookie
   (8 bytes, a keyed hash of the address and the minute, so the relay
   stores nothing); the C64 repeats its request with the cookie, and
   from then on the address counts as checked until it goes silent.
   Every answer to an unchecked address is no larger than its request.
   Costs the C64 one round trip when it joins; protocol version 4.
2. Floods. Per address: datagrams a second (a player sends about 27:
   INPUT at 25/s plus RESULT and HELLO), one player slot (another HELLO
   from the same address and port replaces it; from other ports of the
   same IP at most 4, for a household behind one router), one REGISTER a
   minute and 5 a day, one QUERY a second. Totals: players, lobbies and
   games capped (say 256, 64, 64) so memory stays bounded; past them
   REFUSED 1 (full). Every field checked; datagrams of the wrong size or
   with bad fields dropped silently (no answer to junk), and a fuzz test
   that sends random and truncated datagrams of each type.
3. Names. The allowed characters only (already); a list of refused words;
   a name nobody has played with for a year is released; an admin
   command (`stats.py`) to rename, delete or ban a name, and a ban list of
   addresses the relay reads at start and on a signal.
4. Statistics. A result is recorded only when every player sends the same
   one, so one player alone cannot lie. What remains is one person with
   two names playing each other to farm wins. Against it: a match counts
   for the leaderboard only if it ran at least a minute and someone
   scored; at most 5 ranked matches a day between the same two names; the
   leaderboard lists names with at least 10 matches. The relay keeps every
   match's inputs (the replay), so a suspect result can be replayed in
   VICE and checked.
5. The host. The DNS name leads to this house's connection, so the real
   exposure is someone flooding it, which nothing on the relay can stop.
   Forward only UDP 6465 and only to the VM; the relay runs as an
   ordinary user with nothing else of the VM reachable from outside; the
   database is backed up nightly. If floods come, move the VM to a cloud
   server (6.1: only the CNAME changes, the games keep their name).
6. Tokens travel unencrypted, so someone on the same network path could
   copy one. Accepted for a hobby game; the admin command can issue a new
   token for a name.

Done when: a test for each limit and for the address check (a forged
request never gets more bytes back than it sent), the fuzz test, and an
hour of fake players with abusive patterns against the relay with its
memory flat.
