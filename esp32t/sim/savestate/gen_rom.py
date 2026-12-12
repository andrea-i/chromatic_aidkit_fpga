"""Generate the save state test ROM (MBC5+RAM+BATTERY, 64 KB ROM, 32 KB RAM) and
the boot ROM stub used in simulation.

usage: gen_rom.py <out_dir> [ram_size_code]
  writes <out_dir>/rom.hex (one byte per line) and
         <out_dir>/BootROMs/cgb_boot.mif.vmem (read by dpram_difV.v)

The program loops forever. Every iteration touches WRAM (banked), HRAM, banked
ROM and banked cart RAM, and folds DIV, LY and an interrupt counter into a
checksum which it writes to cart RAM. The vblank interrupt touches VRAM (both
banks), OAM and both CGB palette RAMs; the timer interrupt counts. The sequence
of cartridge writes therefore depends on the complete machine state, timing
included: replaying from a loaded state must reproduce it exactly.
"""
import os
import sys

out = sys.argv[1]
ram_code = int(sys.argv[2], 0) if len(sys.argv) > 2 else 0x03

ROM_SIZE = 0x10000
rom = bytearray(ROM_SIZE)
# banked ROM pattern (banks 1..3, and bank 0 above the program)
for a in range(0x4000, ROM_SIZE):
    rom[a] = ((a >> 14) * 0x35 + (a & 0xFF) * 3 + ((a >> 8) & 0x3F)) & 0xFF


class Asm:
    def __init__(self, org):
        self.pc = org
        self.labels = {}
        self.fix = []          # (pos, label, kind)

    def emit(self, *bs):
        for b in bs:
            rom[self.pc] = b & 0xFF
            self.pc += 1

    def label(self, name):
        self.labels[name] = self.pc

    def jr(self, op, name):
        self.emit(op, 0)
        self.fix.append((self.pc - 1, name, 'rel'))

    def jp(self, op, name):
        self.emit(op, 0, 0)
        self.fix.append((self.pc - 2, name, 'abs'))

    def resolve(self):
        for pos, name, kind in self.fix:
            t = self.labels[name]
            if kind == 'rel':
                d = t - (pos + 1)
                assert -128 <= d <= 127, name
                rom[pos] = d & 0xFF
            else:
                rom[pos] = t & 0xFF
                rom[pos + 1] = t >> 8


a = Asm(0x150)
E = a.emit
# opcodes
NOP, DI, EI, RETI = 0x00, 0xF3, 0xFB, 0xD9
LD_SP, LD_HL = 0x31, 0x21
LD_A, LD_B, LD_C, LD_H, LD_L = 0x3E, 0x06, 0x0E, 0x26, 0x2E
LD_nn_A, LD_A_nn = 0xEA, 0xFA
LDH_n_A, LDH_A_n = 0xE0, 0xF0
LD_HL_A, LD_A_HL = 0x77, 0x7E
INC_A, DEC_B, XOR_A, RRCA = 0x3C, 0x05, 0xAF, 0x0F
ADD_A_B, ADD_A_n, AND_n = 0x80, 0xC6, 0xE6
LD_B_A, LD_A_B, LD_C_A, LD_A_C, LD_L_A = 0x47, 0x78, 0x4F, 0x79, 0x6F
JR, JR_NZ, JP = 0x18, 0x20, 0xC3
PUSH_AF, POP_AF, PUSH_HL, POP_HL, PUSH_BC, POP_BC = 0xF5, 0xF1, 0xE5, 0xE1, 0xC5, 0xC1


def fold_b():      # FF81 += B
    E(LDH_A_n, 0x81, ADD_A_B, LDH_n_A, 0x81)


a.label('start')
E(DI, LD_SP, 0xF0, 0xDF)
E(LD_A, 0x0A, LD_nn_A, 0x00, 0x00)          # cart RAM enable
E(LD_A, 0x80, LDH_n_A, 0x26)                # sound on
E(LD_A, 0x77, LDH_n_A, 0x24, LD_A, 0xF3, LDH_n_A, 0x25)
# CGB palettes, auto increment
E(LD_A, 0x80, LDH_n_A, 0x68, LD_B, 64, LD_A, 0x11)
a.label('pl1'); E(LDH_n_A, 0x69, ADD_A_n, 0x07, DEC_B); a.jr(JR_NZ, 'pl1')
E(LD_A, 0x80, LDH_n_A, 0x6A, LD_B, 64, LD_A, 0x23)
a.label('pl2'); E(LDH_n_A, 0x6B, ADD_A_n, 0x0B, DEC_B); a.jr(JR_NZ, 'pl2')
E(XOR_A, LDH_n_A, 0x80, LDH_n_A, 0x81, LDH_n_A, 0x82)
E(LDH_n_A, 0x06)                            # TMA
E(LD_A, 0x05, LDH_n_A, 0x07)                # TAC: on, 262144 Hz
E(LD_A, 0x91, LDH_n_A, 0x40)                # LCD on, BG on
E(LD_A, 0x05, LDH_n_A, 0xFF)                # IE: vblank + timer
E(XOR_A, LDH_n_A, 0x0F, EI)

a.label('main')
E(LDH_A_n, 0x80, INC_A, LDH_n_A, 0x80, LD_C_A)          # C = ++cnt
E(LD_H, 0xC0, LD_L_A, LD_HL_A)                           # WRAM bank 0
E(AND_n, 0x07, LDH_n_A, 0x70)                            # SVBK
E(LD_H, 0xD0, LD_A_C, LD_L_A, LD_A_HL, LD_B_A)           # old banked WRAM value
E(LD_A_C, ADD_A_B, LD_HL_A)
fold_b()
E(LD_A_C, AND_n, 0x03, LD_nn_A, 0x00, 0x20)              # ROM bank
E(LD_H, 0x40, LD_L_A, LD_A_HL, LD_B_A)                   # (L = bank; fine)
fold_b()
E(LD_H, 0x40, LD_A_C, LD_L_A, LD_A_HL, LD_B_A)
fold_b()
E(LD_A_C, RRCA, RRCA, AND_n, 0x03, LD_nn_A, 0x00, 0x40)  # RAM bank
E(LD_H, 0xA0, LD_A_C, LD_L_A, LD_A_HL, LD_B_A)
fold_b()
E(LDH_A_n, 0x81, LD_HL_A)                                # cart RAM write
E(LDH_A_n, 0x04, LD_B_A)                                 # DIV
E(LDH_A_n, 0x44, ADD_A_B, LD_B_A)                        # LY
E(LDH_A_n, 0x82, ADD_A_B, LD_B_A)                        # timer irq count
E(LDH_A_n, 0x41, ADD_A_B)                                # STAT
E(LD_nn_A, 0xFF, 0xBF)                                   # cart RAM write
a.jp(JP, 'main')

a.label('vblank')
E(PUSH_AF, PUSH_HL, PUSH_BC)
E(LDH_A_n, 0x80, AND_n, 0x01, LDH_n_A, 0x4F)             # VBK
E(LDH_A_n, 0x80, LD_L_A, LD_H, 0x98, LD_A_HL, INC_A, LD_HL_A, LD_B_A)
fold_b()
E(LDH_A_n, 0x80, AND_n, 0x9F, LD_L_A, LD_H, 0xFE)        # OAM
E(LD_A_HL, ADD_A_n, 0x05, LD_HL_A, LD_B_A)
fold_b()
E(LDH_A_n, 0x80, AND_n, 0x3F, LDH_n_A, 0x68, LDH_A_n, 0x69, LD_B_A)   # BG palette
E(ADD_A_n, 0x13, LDH_n_A, 0x69)
fold_b()
E(LDH_A_n, 0x80, AND_n, 0x3F, LDH_n_A, 0x6A, LDH_A_n, 0x6B, LD_B_A)   # OBJ palette
E(ADD_A_n, 0x29, LDH_n_A, 0x6B)
fold_b()
E(LDH_A_n, 0x81, LD_nn_A, 0xFE, 0xBF)                    # cart RAM write
E(POP_BC, POP_HL, POP_AF, RETI)

a.label('timer')
E(PUSH_AF, LDH_A_n, 0x82, INC_A, LDH_n_A, 0x82, POP_AF, RETI)
a.resolve()
assert a.pc < 0x4000

# vectors and header
v = Asm(0x40); v.jp(JP, 'vblank'); v.labels = a.labels; v.resolve()
v = Asm(0x50); v.jp(JP, 'timer'); v.labels = a.labels; v.resolve()
rom[0x100:0x104] = bytes([NOP, JP, 0x50, 0x01])
title = b"SSTEST"
rom[0x134:0x144] = title + bytes(16 - len(title))
rom[0x143] = 0x80              # CGB compatible
rom[0x147] = 0x1B              # MBC5+RAM+BATTERY
rom[0x148] = 0x01              # 64 KB
rom[0x149] = ram_code
rom[0x14A] = 0x01
rom[0x14B] = 0x33
c = 0
for i in range(0x134, 0x14D):
    c = (c - rom[i] - 1) & 0xFF
rom[0x14D] = c
g = sum(rom) - rom[0x14E] - rom[0x14F]
rom[0x14E] = (g >> 8) & 0xFF
rom[0x14F] = g & 0xFF

os.makedirs(os.path.join(out, "BootROMs"), exist_ok=True)
with open(os.path.join(out, "rom.hex"), "w") as f:
    f.write("\n".join("%02X" % b for b in rom) + "\n")

# boot ROM stub: SP, CGB mode (KEY0 = 0x80 from 0x143), A = 0x11, unmap at 0xFE
boot = bytearray(2048)
boot[0:3] = bytes([LD_SP, 0xFE, 0xFF])
boot[3:7] = bytes([LD_A, 0x80, LDH_n_A, 0x4C])
boot[0xFC:0x100] = bytes([LD_A, 0x11, LDH_n_A, 0x50])
with open(os.path.join(out, "BootROMs", "cgb_boot.mif.vmem"), "w") as f:
    f.write("\n".join("%02X" % b for b in boot) + "\n")
print("rom: program end 0x%04X, labels %s" % (a.pc, {k: hex(x) for k, x in a.labels.items()}))
