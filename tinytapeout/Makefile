# ==============================================================================
# File: tinytapeout/Makefile
# Description: Root Makefile for Tiny Tapeout submission tree (tt_um_proto_emu)
# ==============================================================================

RTL_DIR ?= ../rtl
SRC_DIR ?= src
TEST_DIR ?= test
DEST ?=

.PHONY: all sync lint test tools pdk harden export clean

all: lint test

# Synchronize RTL sources from canonical ../rtl into src/
sync:
	@echo "Syncing canonical RTL sources from $(RTL_DIR) to $(SRC_DIR)..."
	cp $(RTL_DIR)/include/proto_pkg.sv $(SRC_DIR)/
	cp $(RTL_DIR)/include/proto_defs.svh $(SRC_DIR)/
	cp $(RTL_DIR)/sbb01_shift/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb03_seq/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb05_time/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb07_host/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/proto_core.sv $(SRC_DIR)/
	@echo "RTL sources synchronized successfully."

# Run Verilator lint matching the LibreLane flow
lint:
	verilator --lint-only -Wall -Wno-fatal \
		-Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNDRIVEN \
		-Wno-PINMISSING -Wno-IMPORTSTAR -Wno-UNUSEDPARAM \
		-Wno-PINCONNECTEMPTY -Wno-SYNCASYNCNET \
		-I$(SRC_DIR) \
		$(SRC_DIR)/proto_pkg.sv \
		$(SRC_DIR)/sram_256x64_bb.v \
		$(SRC_DIR)/tt_um_proto_emu.sv

# Run cocotb smoke test in test/
test:
	$(MAKE) -C $(TEST_DIR)

# Fetch tt-support-tools (ihp-sg13cmos5l branch)
tools:
	@if [ ! -d "tt" ]; then \
		echo "Cloning tt-support-tools (ihp-sg13cmos5l)..."; \
		git clone --depth 1 -b ihp-sg13cmos5l https://github.com/TinyTapeout/tt-support-tools.git tt; \
	else \
		echo "tt directory already exists."; \
	fi

# Fetch IHP PDK at pinned CI revision (2bbec75)
pdk:
	@echo "PDK setup requires IHP-Open-PDK @ 2bbec75"

# Local hardening run via LibreLane inside Docker
harden: tools
	python3 ./tt/tt_tool.py --create-user-config --ihp
	python3 ./tt/tt_tool.py --harden --ihp

# Export to clean Tiny Tapeout template checkout
export:
	@if [ -z "$(DEST)" ]; then \
		echo "Error: DEST not set. Usage: make export DEST=<path_to_template_checkout>"; \
		exit 1; \
	fi
	@echo "Exporting submission tree to $(DEST)..."
	rsync -av --exclude='.git' --exclude='runs' --exclude='sim_build' --exclude='tt' ./ $(DEST)/
	@echo "Export completed."

clean:
	rm -rf sim_build runs
	$(MAKE) -C $(TEST_DIR) clean 2>/dev/null || true
