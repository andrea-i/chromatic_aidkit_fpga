#!/bin/sh
# Save state simulations. usage: run_sim.sh [link|emu|all] [extra iverilog -P/-D args]
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
export PATH=/c/tools/oss-cad-suite/bin:/c/tools/oss-cad-suite/lib:$PATH
S=$HERE/../../src
B=$HERE/build
mkdir -p $B/run
what=${1:-all}; shift || true

if [ "$what" = link ] || [ "$what" = all ]; then
  rm -f $B/tb_link.vvp
  iverilog -g2012 -o $B/tb_link.vvp $HERE/tb_link.v $HERE/models/psram_port_model.v \
     $S/rtl/SS/ss_spi_link.v $S/rtl/SS/ss_psram_bridge.v
  vvp -n $B/tb_link.vvp | tail -12
fi

if [ "$what" = emu ] || [ "$what" = all ]; then
  [ -f $B/vhdl/GBse_syn.v ] || sh $HERE/gen_vhdl.sh > $B/gen.log 2>&1
  python $HERE/gen_rom.py $B/run 0x03
  rm -f $B/tb_emu_ss.vvp
  iverilog -g2012 -s tb_emu_ss "$@" -o $B/tb_emu_ss.vvp $HERE/tb_emu_ss.v \
     $HERE/models/psram_port_model.v $HERE/models/psram_arb_model.v $HERE/models/cart_mbc5_model.v $HERE/models/eReg_SavestateV.v $HERE/models/gowin_stubs.v \
     $S/rtl/EMU/emu_system_top.v $S/rtl/EMU/cart.v $S/rtl/EMU/cartridge_interface.v \
     $S/rtl/EMU/audio_filter.v $S/rtl/EMU/audio_iir1_dsp.v $S/rtl/EMU/audio_biquad_dsp.v \
     $S/rtl/EMU/CORE/gb.v $S/rtl/EMU/CORE/link.v $S/rtl/EMU/CORE/sprites.v $S/rtl/EMU/CORE/video.v \
     $S/rtl/EMU/CORE/videoBypass.v $S/rtl/EMU/CORE/dpramV.v $S/rtl/EMU/CORE/dpramV_shared.v $S/rtl/EMU/CORE/dpram_difV.v $S/rtl/EMU/CORE/cheatcodes.sv \
     $S/Gameboy_MiSTer/rtl/hdma.v $S/Gameboy_MiSTer/rtl/timer.v \
     $S/rtl/SS/ss_psram_bridge.v $S/rtl/SS/ss_mbc_shadow.v $S/rtl/SS/ss_cart_engine.v $S/rtl/SS/ss_ctrl.v \
     $B/vhdl/*.v 2>&1 | grep -v "warning: Some\|timescale\|extra parameter\|: Use \|: Found\|inherit" || true
  [ -n "$NORUN" ] || (cd $B/run && vvp -n $B/tb_emu_ss.vvp)
fi
