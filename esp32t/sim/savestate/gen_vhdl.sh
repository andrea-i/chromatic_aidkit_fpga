#!/bin/sh
# Convert the VHDL parts of the core to Verilog with GHDL (synthesis), so the
# whole design can be simulated with Icarus Verilog.
set -e
GHDL=${GHDL:-/c/tools/ghdl/ucrt64/bin/ghdl}
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=$HERE/../../src
B=$HERE/build/vhdl
mkdir -p "$B"
cd "$B"
OPTS="--std=08 -frelaxed -fsynopsys"

FILES="
$SRC/rtl/EMU/CORE/bus_savestates.vhd
$SRC/Gameboy_MiSTer/rtl/reg_savestates.vhd
$SRC/rtl/EMU/CORE/gb_savestates.vhd
$SRC/Gameboy_MiSTer/rtl/gb_statemanager.vhd
$SRC/rtl/EMU/CORE/speedcontrol.vhd
$SRC/Gameboy_MiSTer/rtl/T80/T80_Pack.vhd
$SRC/Gameboy_MiSTer/rtl/T80/T80_ALU.vhd
$SRC/Gameboy_MiSTer/rtl/T80/T80_Reg.vhd
$SRC/rtl/EMU/CORE/T80/T80_MCode.vhd
$SRC/rtl/EMU/CORE/T80/T80.vhd
$SRC/rtl/EMU/CORE/T80/GBse.vhd
$SRC/rtl/EMU/CORE/gbc_snd.vhd
"
rm -f work-obj08.cf
for f in $FILES; do $GHDL -a $OPTS "$f"; done

syn() {  # entity [generics...]
    e=$1; shift
    $GHDL --synth $OPTS "$@" --out=verilog $e > ${e}_syn.v
}
syn gb_savestates
syn gb_statemanager -gSoftmap_SaveState_ADDR=1048576 -gSoftmap_Rewind_ADDR=1048576
syn speedcontrol
syn GBse
syn gbc_snd
echo "VHDL -> Verilog done"
