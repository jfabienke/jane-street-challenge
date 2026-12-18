# ==============================================================================
# Makefile: Tang Nano 20K FPGA Target for Jane Street Protocol Emulator
# Target: Gowin GW2AR-LV18QN88C8/I7 (Tang Nano 20K rev 3923)
# ==============================================================================

PROJECT = proto_emu_tangnano20k
TOP_MODULE = fpga_top

# Toolchain Paths (auto-detect from tang-nano workspace if available)
TANG_NANO_DIR ?= $(abspath ../../tang-nano)
VENV_BIN       ?= $(TANG_NANO_DIR)/.venv/bin
NEXTPNR        ?= $(TANG_NANO_DIR)/nextpnr/build/nextpnr-himbaechel
GOWIN_PACK     ?= $(VENV_BIN)/gowin_pack
OPENFPGALOADER ?= openFPGALoader

YOSYS          ?= yosys

# RTL Sources
RTL_DIR        = ../rtl
PKG_SRC        = $(RTL_DIR)/include/proto_pkg.sv
CORE_SRCS      = $(RTL_DIR)/proto_core.sv \
                 $(wildcard $(RTL_DIR)/sbb01_shift/*.sv) \
                 $(wildcard $(RTL_DIR)/sbb02_line/*.sv) \
                 $(wildcard $(RTL_DIR)/sbb03_seq/*.sv) \
                 $(wildcard $(RTL_DIR)/sbb04_io/*.sv) \
                 $(wildcard $(RTL_DIR)/sbb05_time/*.sv) \
                 $(wildcard $(RTL_DIR)/sbb06_fifo/*.sv) \
                 $(wildcard $(RTL_DIR)/sbb07_host/*.sv)
FPGA_SRCS      = rtl/fpga_sram_macro.sv rtl/fpga_spi_shim.sv rtl/fpga_oracle_bist.sv rtl/fpga_top.sv

ALL_SRCS       = $(PKG_SRC) $(CORE_SRCS) $(FPGA_SRCS)
HOST          ?= spi
CLK_PROFILE   ?= 50mhz
GL_NETLIST    ?= 0
PDK_ROOT      ?= $(HOME)/.pdk
STDCELL_LIB   ?= $(PDK_ROOT)/ihp-sg13cmos5l/libs.ref/sg13cmos5l_stdcell/lib/sg13cmos5l_stdcell_typ_1p20V_25C.lib
TT_GL_NETLIST ?= ../tinytapeout/tt_submission/tt_um_jfabienke_proto_emu.v
BIST_RTL_SRCS  = $(RTL_DIR)/sbb01_shift/sbb01_galois_crc.sv \
                 $(RTL_DIR)/sbb05_time/sbb05_down_counter.sv \
                 $(RTL_DIR)/sbb05_time/sbb05_frac_baud.sv

ifeq ($(HOST),pico)
  CONSTRAINTS  = constraints/tangnano20k_pico.cst
  SYNTH_DEFS   = -DFPGA_SYNTH -DPICO_HOST_BUS
else
  CONSTRAINTS  = constraints/tangnano20k.cst
  SYNTH_DEFS   = -DFPGA_SYNTH
endif

ifeq ($(CLK_PROFILE),60mhz)
  SYNTH_DEFS  += -DCLK_PROFILE_60MHZ
  OUT_NAME     = $(PROJECT)_60mhz
else ifeq ($(CLK_PROFILE),48mhz)
  SYNTH_DEFS  += -DCLK_PROFILE_48MHZ
  OUT_NAME     = $(PROJECT)_48mhz
else ifeq ($(CLK_PROFILE),24mhz)
  SYNTH_DEFS  += -DCLK_PROFILE_24MHZ
  OUT_NAME     = $(PROJECT)_24mhz
else
  OUT_NAME     = $(PROJECT)
endif

# Separate SPI and parallel builds even when their clocks and PHYs match.
ifeq ($(HOST),pico)
  OUT_NAME    := $(OUT_NAME)_pico
endif

ifeq ($(USB_HOST_DIFF_PHY),1)
  SYNTH_DEFS  += -DUSB_HOST_DIFF_PHY
  OUT_NAME    := $(OUT_NAME)_dphy
endif

ifeq ($(USB_DEV_DIFF_PHY),1)
  SYNTH_DEFS  += -DUSB_DEV_DIFF_PHY
  OUT_NAME    := $(OUT_NAME)_devdphy
endif

ifeq ($(USB_FS_DEV_DIFF_PHY),1)
  SYNTH_DEFS  += -DUSB_FS_DEV_DIFF_PHY
  OUT_NAME    := $(OUT_NAME)_fsdevdphy
endif

ifeq ($(GL_NETLIST),1)
  SYNTH_DEFS  += -DUSE_GL_NETLIST
  OUT_NAME    := $(OUT_NAME)_gl
endif

BUILD_DIR      = build

.PHONY: all synth pnr pack prog clean

all: pack

$(BUILD_DIR):
	mkdir -p $(BUILD_DIR)

# 1. Synthesis with Yosys synth_gowin
synth: $(BUILD_DIR)/$(OUT_NAME).json

ifeq ($(GL_NETLIST),1)
$(BUILD_DIR)/$(OUT_NAME).json: $(TT_GL_NETLIST) $(FPGA_SRCS) rtl/fpga_ihp_sram_shim.sv | $(BUILD_DIR)
	$(YOSYS) -p "read_liberty -ignore_miss_func -ignore_miss_dir -ignore_miss_data_latch $(STDCELL_LIB); \
	             read_verilog -noautowire $(TT_GL_NETLIST); \
	             delete t:sg13cmos5l_decap_* t:sg13cmos5l_fill_* t:sg13cmos5l_antennanp; \
	             read_verilog -sv $(SYNTH_DEFS) -I$(RTL_DIR)/include $(PKG_SRC) $(BIST_RTL_SRCS) $(FPGA_SRCS) rtl/fpga_ihp_sram_shim.sv; \
	             synth_gowin -family gw2a -nowidelut -top $(TOP_MODULE) -json $@"
else
$(BUILD_DIR)/$(OUT_NAME).json: $(ALL_SRCS) | $(BUILD_DIR)
	$(YOSYS) -p "read_verilog -sv $(SYNTH_DEFS) -I$(RTL_DIR)/include $(ALL_SRCS); synth_gowin -family gw2a -nowidelut -top $(TOP_MODULE) -json $@"
endif

# 2. Place and Route with nextpnr-himbaechel (default 50.143 MHz rPLL, >= 90 MHz timing signoff)
FREQ ?= 90
SEED ?= 1

pnr: $(BUILD_DIR)/$(OUT_NAME)_pnr.json

$(BUILD_DIR)/$(OUT_NAME)_pnr.json: $(BUILD_DIR)/$(OUT_NAME).json $(CONSTRAINTS)
	$(NEXTPNR) \
		--device GW2AR-LV18QN88C8/I7 \
		--vopt family=GW2A-18C \
		--vopt cst=$(CONSTRAINTS) \
		--freq $(FREQ) \
		--seed $(SEED) \
		--json $(BUILD_DIR)/$(OUT_NAME).json \
		--write $@

# 3. Bitstream Generation with gowin_pack
pack: $(BUILD_DIR)/$(OUT_NAME).fs

$(BUILD_DIR)/$(OUT_NAME).fs: $(BUILD_DIR)/$(OUT_NAME)_pnr.json
	$(GOWIN_PACK) -d GW2A-18C -o $@ $<

# 4. Program into Tang Nano 20K SRAM (Instant 1-second load, no flash wear)
prog: $(BUILD_DIR)/$(OUT_NAME).fs
	$(OPENFPGALOADER) -b tangnano20k -m $(BUILD_DIR)/$(OUT_NAME).fs

clean:
	rm -rf $(BUILD_DIR)
