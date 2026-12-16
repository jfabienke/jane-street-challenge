# ==============================================================================
# File: tinytapeout/Makefile
# Description: Root Makefile for Tiny Tapeout submission tree (tt_um_proto_emu)
# ==============================================================================

RTL_DIR ?= ../rtl
SRC_DIR ?= src
TEST_DIR ?= test
DEST ?=
PDK_ROOT ?= $(HOME)/.pdk
TT_TOOLS_REV := d66cf179e7bc4d296362ab7e2e3b344dc3c4f665

.PHONY: all sync check-sync lint test tools pdk harden export clean

all: lint test

# Synchronize RTL sources from canonical ../rtl into src/
sync:
	@echo "Syncing canonical RTL sources from $(RTL_DIR) to $(SRC_DIR)..."
	cp $(RTL_DIR)/include/proto_pkg.sv $(SRC_DIR)/
	cp $(RTL_DIR)/include/proto_defs.svh $(SRC_DIR)/
	cp $(RTL_DIR)/sbb01_shift/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb03_seq/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb02_line/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb04_io/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb05_time/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb06_fifo/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/sbb07_host/*.sv $(SRC_DIR)/
	cp $(RTL_DIR)/proto_core.sv $(SRC_DIR)/
	@echo "RTL sources synchronized successfully."

# Check that mirrored RTL sources in src/ match canonical ../rtl
check-sync:
	@echo "Checking RTL freshness between $(RTL_DIR) and $(SRC_DIR)..."
	@DIFF_FAILED=0; \
	for f in $(RTL_DIR)/include/proto_pkg.sv \
	         $(RTL_DIR)/include/proto_defs.svh \
	         $(RTL_DIR)/proto_core.sv \
	         $(RTL_DIR)/sbb01_shift/*.sv \
	         $(RTL_DIR)/sbb03_seq/*.sv \
	         $(RTL_DIR)/sbb02_line/*.sv \
	         $(RTL_DIR)/sbb04_io/*.sv \
	         $(RTL_DIR)/sbb05_time/*.sv \
	         $(RTL_DIR)/sbb06_fifo/*.sv \
	         $(RTL_DIR)/sbb07_host/*.sv; do \
		base=$$(basename $$f); \
		if ! cmp -s "$$f" "$(SRC_DIR)/$$base"; then \
			echo "OUT OF SYNC: $$base differs from $(RTL_DIR)"; \
			DIFF_FAILED=1; \
		fi; \
	done; \
	if [ $$DIFF_FAILED -ne 0 ]; then \
		echo "ERROR: RTL sources in $(SRC_DIR) are out of sync with $(RTL_DIR). Run 'make sync' first."; \
		exit 1; \
	fi; \
	echo "RTL freshness check passed: $(SRC_DIR) is up to date."

# Run Verilator lint matching the LibreLane flow
lint: check-sync
	verilator --lint-only -Wall -Wno-fatal \
		-Wno-DECLFILENAME -Wno-UNUSEDSIGNAL -Wno-UNDRIVEN \
		-Wno-PINMISSING -Wno-IMPORTSTAR -Wno-UNUSEDPARAM \
		-Wno-PINCONNECTEMPTY -Wno-SYNCASYNCNET \
		-I$(SRC_DIR) \
		$(SRC_DIR)/proto_pkg.sv \
		$(SRC_DIR)/sram_256x64_bb.v \
		$(SRC_DIR)/tt_um_proto_emu.sv

COCOTB_RUN ?= $(shell which cocotb-config >/dev/null 2>&1 || echo "uv run --with-requirements $(TEST_DIR)/requirements.txt")

# Run cocotb smoke test in test/
test:
	$(COCOTB_RUN) $(MAKE) -C $(TEST_DIR) PDK_ROOT="$(PDK_ROOT)"

# Pin the TT frontend used to prepare the submitted 4x4 build. In the nested
# local layout, GitPython needs to search one directory up for the parent repo.
tools:
	@set -e; if [ ! -e tt ]; then \
		git init -q tt; \
		git -C tt remote add origin https://github.com/TinyTapeout/tt-support-tools.git; \
		git -C tt fetch --depth 1 origin $(TT_TOOLS_REV); \
		git -C tt checkout -q --detach FETCH_HEAD; \
		if [ ! -e .git ]; then \
			python3 -c 'from pathlib import Path; p = Path("tt/project.py"); p.write_text(p.read_text().replace("Repo(self.local_dir)", "Repo(self.local_dir, search_parent_directories=True)"))'; \
		fi; \
	fi; \
	if [ "$$(git -C tt rev-parse HEAD)" != "$(TT_TOOLS_REV)" ]; then \
		echo "Expected tt-support-tools $(TT_TOOLS_REV). Existing tt/ left untouched." >&2; exit 1; \
	fi

# Fetch IHP PDK at pinned CI revision (2bbec75)
pdk:
	@echo "PDK setup requires IHP-Open-PDK @ 2bbec75"

# Local hardening run via LibreLane inside Docker
harden: tools check-sync
	PATH="$(CURDIR)/.venv/bin:$$PATH" DYLD_FALLBACK_LIBRARY_PATH=/opt/zb/lib:/opt/homebrew/lib PDK_ROOT="$(PDK_ROOT)" python3 ./tt/tt_tool.py --create-user-config --ihp
	PATH="$(CURDIR)/.venv/bin:$$PATH" DYLD_FALLBACK_LIBRARY_PATH=/opt/zb/lib:/opt/homebrew/lib PDK_ROOT="$(PDK_ROOT)" python3 ./tt/tt_tool.py --harden --ihp

# Create Tiny Tapeout submission package
submission:
	PATH="$(CURDIR)/.venv/bin:$$PATH" DYLD_FALLBACK_LIBRARY_PATH=/opt/zb/lib:/opt/homebrew/lib python3 ./tt/tt_tool.py --create-tt-submission --ihp

# Run Tiny Tapeout precheck (full KLayout SG13CMOS5L DRC deck)
precheck:
	(cd tt/precheck && PATH="$(CURDIR)/.venv/bin:$$PATH" DYLD_FALLBACK_LIBRARY_PATH=/opt/zb/lib:/opt/homebrew/lib PDK_ROOT="$(PDK_ROOT)" PDK=ihp-sg13cmos5l python3 precheck.py --tech ihp-sg13cmos5l --gds "$$PWD/../../tt_submission/tt_um_jfabienke_proto_emu.gds")

# Export to clean Tiny Tapeout template checkout
export:
	@if [ -z "$(DEST)" ]; then \
		echo "Error: DEST not set. Usage: make export DEST=<path_to_template_checkout>"; \
		exit 1; \
	fi
	@echo "Exporting submission tree to $(DEST)..."
	rsync -av --exclude='.git' --exclude='runs' --exclude='sim_build' --exclude='tt' --exclude='.venv' --exclude='tt_submission' ./ $(DEST)/
	@echo "Export completed."

clean:
	rm -rf sim_build runs
	$(MAKE) -C $(TEST_DIR) clean 2>/dev/null || true
