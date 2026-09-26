# ============================================================================
# File: src/base.sdc
# Timing constraints for tt_um_proto_emu, 50 MHz (CLOCK_PERIOD 20 ns).
# Selected by FALLBACK_SDC_FILE in src/config.json.
#
# LibreLane's own base.sdc creates the clock on CLOCK_PORT and applies the
# default IO delays, driving cell and output load; the lines below then
# override the IO model with the one Tiny Tapeout projects commonly use for
# the TT mux (after Michael Bell's TinyQV constraints, as used by
# kdp1965/ihp-um-janestreet-prism).
# ============================================================================

read_sdc $::env(SCRIPTS_DIR)/base.sdc

set clk_name [get_clocks $::env(CLOCK_PORT)]
set period   $::env(CLOCK_PERIOD)

# Duty-cycle uncertainty through the high-capacitance TT clock mux. Applies
# to rise->fall and fall->rise paths only; proto_core is posedge-only, so
# this is a guard against a negedge flop sneaking in.
set_clock_uncertainty 2.5 -rise_from clk -fall_to clk
set_clock_uncertainty 2   -fall_from clk -rise_to clk

# rst_n only feeds the 2-FF reset synchronizer in tt_um_proto_emu.
set_input_delay 1.5 -clock $clk_name {rst_n}

# Inputs: the driver (RP2350 on the TT demo board, or the protocol device on
# the PMODs) is modelled as launching on the falling edge, leaving 35% of the
# period for pin -> first flop.
#   ui_in  : host bus, 2-FF synchronized in sbb07_framer (ui_sync0/1)
#   uio_in : protocol channels. NOTE: currently fed raw into SBB-01/03/05
#            (no synchronizer yet, SBB-04 not integrated); these paths will
#            show up as the tightest input paths until the sync lands.
set input_max [expr $period * 0.65]
set input_min [expr $period * 0.20]
set_input_delay -clock $clk_name -max $input_max {ui_in uio_in}
set_input_delay -clock $clk_name -min $input_min {ui_in uio_in}

# Outputs: uo_out is flop-driven (uo_data_out, host_dreq_reg, irq_line_reg)
# and uio_oe is constant, so a tight max delay costs nothing and keeps each
# bus coherent within a beat. NOTE: uio_out[0] (tx_serial_out) is currently
# combinational from the SRAM's A_DOUT (sbb01_tx_serializer.sv eff_dir
# depends on the microcode's SHIFT_EN/SHIFT_DIR), so it is the worst setup
# path of the first harden (SRAM clk->Q + ~1.8 ns of logic against 7 ns).
# Registering the TX pin fixes both the timing and the pin glitch.
set output_max [expr $period * 0.65]
set output_min 1
set_output_delay -clock $clk_name -max $output_max {uo_out uio_out uio_oe}
set_output_delay -clock $clk_name -min $output_min {uo_out uio_out uio_oe}
