# Arena

A networked multiplayer shooter for the Commodore 64. Two to four ships fly
around a 1024x1024 arena that wraps on every side, each machine following
its own ship. Players can be on the network (through a relay server) or
bots, and the game runs in lockstep: every machine runs the same steps from
the same joystick bytes and checks that it agrees with the others.

There are two versions of one game (`src/arena_core.inc` decides everything,
so the two play together and agree on every checksum):

- **ARENA-X** (`src/arena.s`) for a C64 with [VIC-X](https://github.com/NebulaSleuth/VIC-X),
  the enhanced VIC-II: tile layers, 4-bit sprites, the blitter, its data in
  XRAM (an REU image). It uses only VIC-X v1 features, so it runs in the VICE
  fork, on the MiSTer and on the Ultimates' VIC-X cores.
- **ARENA-64** (`src/arena64.s`) for a stock C64 (VIC-II only, no REU).

`src/arena_boot.s` is a launcher that starts the one that fits the machine.
On the network the game talks through the Ultimate's UCI network target, to
the relay server, which is its own repository:
[Relay](https://github.com/NebulaSleuth/Relay).

The design, the protocol, what was measured on real hardware and the
milestones are in [notes/arena.md](notes/arena.md).

## Building

Clone with the kit: `git clone --recursive`, or `git submodule update --init`
after a plain clone. `kit/` is [vicx-kit](https://github.com/NebulaSleuth/vicx-kit),
the VIC-X games' shared start-up, loader, hardware headers and build tools.

Needs:

- cc65 (`ca65`, `ld65`): set `VICX_CC65` to its `bin` folder.
- Python 3. `src/build.py` (the VIC-X version) needs nothing else;
  `src/arena64_build.py` (the stock C64 version) needs numpy and Pillow.
- For `--check` and for disks bigger than a 1541's: the VICE fork with VIC-X
  (`VICX_X64SC`, `VICX_C1541`; `VICX_DLLDIR` for its DLLs on Windows).

```
cd src
python build.py                 # build/arena.prg, arena.reu, arena.dat, arena.d64, arena.mgl
python build.py --check         # also runs it headless: build/arena-check.png
python arena64_build.py         # build/arena64/arena64.prg
python arena64_build.py --disk  # also build/arena-both.d64: ARENA (launcher), ARENA-X,
                                # ARENA.DAT, ARENA-64
```

Build options, as environment variables:

- `VICX_DEMO_DEFS`: symbols for ca65, e.g. `NET` (a network build),
  `AUTOPLAY SEED=$1234` (all bots, a fixed seed, the checksum shown at a set
  step), `REPLAY` (plays back a relay session and checks its checksums).
- `ARENA_RELAY`: the relay's `host:port` (default
  `arena.nebulasleuth.com:6465`). A `VICX.RLY` file overrides it; see Running.
- `ARENA_REPLAY`, `ARENA_SLOT`: for REPLAY builds, the relay's `.replay` file
  (its `.log` beside it) and the slot whose checksums to check.
- `ARENA_NAME`, `ARENA_GROUP`, `ARENA_TOKEN`: the player's defaults.

## Running

`VICX.RLY` changes the relay without a new build. It is a plain text file
holding one line, `host[:port]`: for example `192.168.1.200` or
`arena.nebulasleuth.com:6465`. Make it in Notepad and put it where
`VICX.ID` is looked for: the root of `/SD`, `/Usb0` or `/Usb1`, else the
Ultimate's home folder. MENU builds read it once at the start, as every
VIC-X game does. The host is 1-63 characters, and the port is 1-65535,
with the built-in port if it's left out. A missing or malformed file means
the built-in relay.

In the VICE fork with VIC-X:

```
x64sc -vicx -reu -reusize 2048 -reuimage build/arena.reu build/arena.prg
x64sc -vicx -reu -reusize 2048 build/arena.d64
```

From the disk image the game loads its own data into XRAM before it starts.
`build/arena-both.d64` runs on any C64 (ARENA-64 without VIC-X). On the
MiSTer, `build/arena.mgl` loads the C64X core, then `arena.reu` and
`arena.prg` from `games/C64X/vicx-demos`.

Joystick in port 2: left and right turn, up thrusts, down brakes, fire
shoots.

`tests/relay_v4.py` checks the relay protocol (version 4, the address
check) in Arena's own code without a board: build with
`VICX_DEMO_DEFS=MENU python arena64_build.py`, then run it with the Relay
repo beside this one (or its path as the argument). It uses the Relay
repo's `client/sim6502.py`, which is not yet committed there.

`tests/hw/` has the network probes used to measure the Ultimates' network
target (`run_net_probe.py`, `run_net_diag.py`; they need a board).

## Layout

- `src/`: the game, its art (`src/art/`, drawn by `tools/gen_arena.py`) and
  build scripts; `src/lib/arena64.cfg` the stock version's memory map.
- `tools/`: the art generator.
- `kit/`: the vicx-kit submodule (VIC-X v2's headers from `kit/hw/v2`, the
  start-up and loader `kit.inc`, the packer and converters in `kit/vicxkit/`).

## License

GPL-3.0-or-later (LICENSE). Copyright (C) 2026 Michael Hartman.
