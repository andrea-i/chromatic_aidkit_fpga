# Save state simulation

Requires Icarus Verilog (OSS CAD Suite), GHDL (for the VHDL parts of the core) and Python 3.

```
sh run_sim.sh link   # SPI link + PSRAM bridge (seconds)
sh run_sim.sh emu    # complete core: save, load, load again, corrupted state (~12 min)
```

Tool paths are set at the top of `run_sim.sh` and `gen_vhdl.sh`.

- `gen_vhdl.sh` converts the VHDL modules (CPU, sound, speedcontrol, save state engine)
  to Verilog with `ghdl --synth` into `build/vhdl/`.
- `gen_rom.py` builds the MBC5 test ROM and a boot ROM stub, which replaces the CGB boot ROM
  so the test program starts at once. The program touches every part of the machine state,
  and its cartridge writes depend on the complete state, timing included.
- `tb_emu_ss.v` takes snapshots of all RAMs, the palettes, the cartridge RAM and the mapper
  registers when saving, and compares them after loading. It also compares the cartridge write
  trace and the CPU's timing register reads after resuming from SAVE with those after LOAD.
- `models/`: PSRAM port model (MultiPortRamCtrl timing), MBC5 cartridge, eReg_SavestateV,
  and a stub for the Gowin DSP primitive.

Known limitation (upstream MiSTer core): the sprite evaluation state in `sprites.v` is not
saved. On the first scanline after a load, STAT can report mode 0 a few cycles early. The test
tolerates only this exact difference.
