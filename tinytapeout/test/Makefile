# ==============================================================================
# File: tinytapeout/test/Makefile
# Description: Cocotb test Makefile for tt_um_proto_emu
# ==============================================================================

SIM ?= icarus
TOPLEVEL_LANG ?= verilog

SRC_DIR = $(PWD)/../src
PROJECT_SOURCES = \
	$(SRC_DIR)/proto_pkg.sv \
	$(SRC_DIR)/sbb01_galois_crc.sv \
	$(SRC_DIR)/sbb01_hft_filter.sv \
	$(SRC_DIR)/sbb01_rx_deserializer.sv \
	$(SRC_DIR)/sbb01_tx_serializer.sv \
	$(SRC_DIR)/sbb01_shift.sv \
	$(SRC_DIR)/sbb03_cond_eval.sv \
	$(SRC_DIR)/sbb03_loop_engine.sv \
	$(SRC_DIR)/sbb03_pc_gen.sv \
	$(SRC_DIR)/sbb03_seq.sv \
	$(SRC_DIR)/sbb02_line.sv \
	$(SRC_DIR)/sbb02_line_coder.sv \
	$(SRC_DIR)/sbb02_rx_decode.sv \
	$(SRC_DIR)/sbb02_tx_stuffer.sv \
	$(SRC_DIR)/sbb04_io.sv \
	$(SRC_DIR)/sbb05_down_counter.sv \
	$(SRC_DIR)/sbb05_frac_baud.sv \
	$(SRC_DIR)/sbb05_glitch_gen.sv \
	$(SRC_DIR)/sbb05_timestamp.sv \
	$(SRC_DIR)/sbb05_time.sv \
	$(SRC_DIR)/sbb06_fifo.sv \
	$(SRC_DIR)/sbb06_fifos.sv \
	$(SRC_DIR)/sbb07_csr_bank.sv \
	$(SRC_DIR)/sbb07_framer.sv \
	$(SRC_DIR)/sbb07_sram_boot.sv \
	$(SRC_DIR)/sbb07_host.sv \
	$(SRC_DIR)/proto_core.sv \
	$(SRC_DIR)/sram_256x64_bb.v \
	$(SRC_DIR)/tt_um_proto_emu.sv

ifneq ($(GATES),yes)

# RTL simulation:
SIM_BUILD = sim_build/rtl
VERILOG_SOURCES += $(PROJECT_SOURCES)
VERILOG_SOURCES += $(PWD)/ihp_sram/RM_IHPSG13_1P_core_behavioral_bm_bist.v
VERILOG_SOURCES += $(PWD)/ihp_sram/RM_IHPSG13_1P_256x64_c2_bm_bist.v
COMPILE_ARGS += -I$(SRC_DIR) -DSIM -DFUNCTIONAL

else

# Gate level simulation:
SIM_BUILD = sim_build/gl
COMPILE_ARGS += -DGL_TEST -DFUNCTIONAL -DUSE_POWER_PINS -DSIM -DUNIT_DELAY=\#1
VERILOG_SOURCES += $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_io/verilog/sg13cmos5l_io.v
VERILOG_SOURCES += $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_udp.v
VERILOG_SOURCES += $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/verilog/sg13cmos5l_stdcell.v
VERILOG_SOURCES += $(PWD)/ihp_sram/RM_IHPSG13_1P_core_behavioral_bm_bist.v
VERILOG_SOURCES += $(PWD)/ihp_sram/RM_IHPSG13_1P_256x64_c2_bm_bist.v
# The repository has a canonical routed netlist. A standalone TT checkout
# instead stages the netlist in test/ before invoking this Makefile.
ifneq ($(wildcard $(CURDIR)/../tt_submission),)
VERILOG_SOURCES += $(CURDIR)/../tt_submission/tt_um_jfabienke_proto_emu.v
else
VERILOG_SOURCES += $(CURDIR)/gate_level_netlist.v
endif

endif

# Include testbench wrapper:
ifeq ($(NO_WAVES),1)
COMPILE_ARGS += -DNO_WAVES
endif
VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL = tb

# Python test module:
MODULE = test

# Cocotb simulation rules:
include $(shell cocotb-config --makefiles 2>/dev/null || echo dummy.mk)/Makefile.sim
