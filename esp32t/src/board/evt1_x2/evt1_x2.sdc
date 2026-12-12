//Copyright (C)2014-2026 GOWIN Semiconductor Corporation.
//All rights reserved.
//File Title: Timing Constraints file
//Tool Version: V1.9.9.03 
//Created Time: 2026-07-08 13:22:26
create_clock -name sclk -period 25 -waveform {0 12.5} [get_ports {QSPI_CLK}]
create_clock -name exclk -period 29.802 -waveform {0 14.901} [get_ports {CLK_FPGA}]
create_clock -name ck24 -period 41.667 -waveform {0 20.833} [get_ports {CLK_24MHz}]
// Save state SPI link from the ESP32 (SCK on I2S_WS, up to 20 MHz). The link logic
// runs on SCK; transfers to xclk are sequenced by CS and synchronized (ss_spi_link.v).
create_clock -name sssck -period 50 -waveform {0 25} [get_ports {I2S_WS}]
create_clock -name usbintsclk -period 8 -waveform {0 4} [get_nets {u_usb_top/u_USB_SoftPHY_Top/usb2_0_softphy/u_usb_20_phy_utmi/u_usb2_0_softphy/u_usb_phy_hs/sclk}] -add
create_generated_clock -name xclk2 -source [get_ports {CLK_FPGA}] -master_clock exclk -divide_by 1 -multiply_by 4 [get_pins {u_Gowin_PLL/PLLA_inst/CLKOUT0}]
create_generated_clock -name pclk -source [get_ports {CLK_FPGA}] -master_clock exclk -divide_by 1 -multiply_by 1 [get_pins {u_Gowin_PLL/PLLA_inst/CLKOUT1}]
create_generated_clock -name gclk -source [get_ports {CLK_FPGA}] -master_clock exclk -divide_by 4 -multiply_by 1 [get_pins {u_Gowin_PLL/PLLA_inst/CLKOUT3}]
create_generated_clock -name xclk -source [get_ports {CLK_FPGA}] -master_clock exclk -divide_by 1 -multiply_by 2 [get_pins {u_Gowin_PLL/PLLA_inst/CLKOUT4}]
create_generated_clock -name hclk -source [get_ports {CLK_FPGA}] -master_clock exclk -divide_by 2 -multiply_by 1 [get_pins {u_Gowin_PLL/PLLA_inst/CLKOUT2}]
// Audio serialization uses gclk with an alternate-cycle enable.
// AUD_BCLK is an output signal; there is no internal audio_bclk clock domain.
create_generated_clock -name PHY_CLKOUT -source [get_ports {CLK_24MHz}] -master_clock ck24 -divide_by 16 -multiply_by 40 [get_pins {u_usb_top/u_Gowin_PLL_USB/PLLA_inst/CLKOUT1}]
create_generated_clock -name fclk_960M -source [get_ports {CLK_24MHz}] -master_clock ck24 -divide_by 1 -multiply_by 40 [get_nets {u_usb_top/fclk_960M}]
// pclk, hclk and gclk share the main PLL reference.
// Preserve their relationships so transfers between them are timed.
// Historical exceptions, disabled in v18.11: these related domains contain
// direct transfers that require setup/hold analysis (including cartridge-to-CPU).
// Keep disabled; any future exception needs a verified crossing/enable contract.
// The original file contained the same three declarations twice.
#set_clock_groups -asynchronous -group [get_clocks {pclk}] -group [get_clocks {hclk}]
#set_clock_groups -asynchronous -group [get_clocks {pclk}] -group [get_clocks {gclk}]
#set_clock_groups -asynchronous -group [get_clocks {hclk}] -group [get_clocks {gclk}]
#set_clock_groups -asynchronous -group [get_clocks {pclk}] -group [get_clocks {hclk}]
#set_clock_groups -asynchronous -group [get_clocks {pclk}] -group [get_clocks {gclk}]
#set_clock_groups -asynchronous -group [get_clocks {hclk}] -group [get_clocks {gclk}]
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {fclk_960M}]
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {usbintsclk}]
# USB and video use independent oscillators. uvc_capture transfers ownership
# through two-flop synchronizers; each RGB line bank is held until acknowledged.
# Keep all relationships within the main PLL timed (see above).
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {hclk}]
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {gclk}]
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {pclk}]
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {xclk}]
set_clock_groups -asynchronous -group [get_clocks {PHY_CLKOUT}] -group [get_clocks {xclk2}]
# Cartridge read contract: data is stable for two pclk periods before CPU
# consumption, so CART_DIN_r1 already captured the same byte on the preceding
# falling edge. This is an assumed bus guarantee, not enforced by these commands.
# Use the launch clock: setup 2 adds one pclk period (29.802 ns), giving
# 44.703 ns nominal falling-pclk to rising-hclk setup time. Hold 1 restores
# the original hold relationship. Limit the exception to cartridge -> CPU;
# DMA destinations and other pclk/hclk transfers retain their normal checks.
# List nested CPU instances explicitly: V1.9.12.03 matched cpu/* only at
# that level in the routed exception report. These are HDL instance names,
# independent of source filenames. Check Regs endpoints in report_exceptions.
set_multicycle_path -setup -start -from [get_regs {u_emu_system_top/u_cart/CART_DIN_r1_*}] -to [get_regs {u_emu_system_top/u_gb/cpu/* u_emu_system_top/u_gb/cpu/u0/* u_emu_system_top/u_gb/cpu/u0/Regs/*}] 2
set_multicycle_path -hold -start -from [get_regs {u_emu_system_top/u_cart/CART_DIN_r1_*}] -to [get_regs {u_emu_system_top/u_gb/cpu/* u_emu_system_top/u_gb/cpu/u0/* u_emu_system_top/u_gb/cpu/u0/Regs/*}] 1
# Chromatic: the same budget for CART_DIN_r1 -> the cartridge strobe registers (cart.v)
# and the registered cart activity (emu_system_top.v). These paths run through the
# CPU's opcode decode (T80 IR_muxed -> MCode Write -> gb.v cart_wr) but never carry
# the data: IR_muxed selects DInst only while updateIR is set (T80.vhd: MCycle 1, or
# MCycle 7 for CB opcodes), and MCode sets Write = '1' only in MCycles 2-5 (default
# '0'), so cart_wr does not depend on CART_DIN_r1. cart_rd uses the registered RD_n.
# Before the save state logic these endpoints met the half-cycle check by placement.
set_multicycle_path -setup -start -from [get_regs {u_emu_system_top/u_cart/CART_DIN_r1_*}] -to [get_regs {u_emu_system_top/u_cart/c_wr* u_emu_system_top/u_cart/c_rd* u_emu_system_top/u_cart/c_dir* u_emu_system_top/cart_act_r*}] 2
set_multicycle_path -hold -start -from [get_regs {u_emu_system_top/u_cart/CART_DIN_r1_*}] -to [get_regs {u_emu_system_top/u_cart/c_wr* u_emu_system_top/u_cart/c_rd* u_emu_system_top/u_cart/c_dir* u_emu_system_top/cart_act_r*}] 1
# Chromatic: hclk -> CART_DIN_r1 (its capture enable rd | DMA_on, sampled on falling
# pclk). The enable changes only after CPU/DMA edges, while CART_A stays unchanged until
# the next bus cycle's address update (cart.v counter 3). The bus value at the first
# falling edge after a change therefore equals the held byte, whether or not it is
# captured, and the CPU uses the byte only after it was stable for two pclk periods
# (contract above). One extra pclk period (-end) for these paths only. CART_D -> D is a
# port path and stays timed by the set_max_delay below.
set_multicycle_path -setup -end -from [get_clocks {hclk}] -to [get_regs {u_emu_system_top/u_cart/CART_DIN_r1_*}] 2
set_multicycle_path -hold -end -from [get_clocks {hclk}] -to [get_regs {u_emu_system_top/u_cart/CART_DIN_r1_*}] 1
# Chromatic: memrst (fClk domain, top.v) enters uvc_capture only as the asynchronous
# assert of its reset synchronizers (source_reset_pipe / usb_reset_pipe, async assert,
# synchronous release). The assertion path through their preset into the capture logic
# is asynchronous by design; release is timed from the pipe flip-flops.
set_false_path -from [get_regs {memrst_s0}] -to [get_regs {u_usb_top/capture/*}]
#set_false_path -from [get_pins {BTN_MENU_filtered_s0/F}] -to [get_regs {u_system_monitor/btnMenu_r1_s0}] 
set_max_delay -from [get_ports {CART_D[*]}] -to [get_clocks {hclk}] 13
set_max_delay -from [get_clocks {hclk}] -to [get_ports {CART_A[*]}] 14
set_max_delay -from [get_clocks {hclk}] -to [get_ports {CART_WR}] 14
set_max_delay -from [get_clocks {hclk}] -to [get_ports {CART_RD}] 14
set_max_delay -from [get_clocks {hclk}] -to [get_ports {CART_CS}] 14
set_max_delay -from [get_clocks {hclk}] -to [get_ports {LINK_SD}] 14
set_max_delay -from [get_clocks {hclk}] -to [get_ports {CART_D[*]}] 14
# Save state SPI link: SCK is unrelated to the FPGA PLL. Command/address/buffers
# are stable while the other domain reads them; status/INFO bytes are sampled
# quasi-static values (the MCU re-reads until two reads agree).
set_clock_groups -asynchronous -group [get_clocks {sssck}] -group [get_clocks {xclk}]
set_clock_groups -asynchronous -group [get_clocks {sssck}] -group [get_clocks {hclk}]
set_clock_groups -asynchronous -group [get_clocks {sssck}] -group [get_clocks {gclk}]
set_clock_groups -asynchronous -group [get_clocks {sssck}] -group [get_clocks {pclk}]
