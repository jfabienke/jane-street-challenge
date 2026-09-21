# ============================================================================
# File: sim/Makefile
# Project: Jane Street Protocol Emulator ASIC (Tiny Tapeout IHP SG13G2)
# ============================================================================

ifeq ($(shell uname -s),Darwin)
export PATH := /usr/bin:$(PATH)
export SDKROOT ?= /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
export AR ?= /usr/bin/ar
endif

VERILATOR = verilator
VERILATOR_FLAGS = -Wall -Wno-DECLFILENAME -Wno-UNUSEDPARAM -Wno-UNUSEDSIGNAL -Wno-IMPORTSTAR \
                  -I../rtl/include --cc --exe --build

.PHONY: all clean run_sbb01 run_sbb03 run_sbb05 run_sbb07 regress

all: run_sbb01 run_sbb03 run_sbb05 run_sbb07 regress

# Self-checking SystemVerilog regression benches (sim/regress/*.sv).
# Uses Icarus Verilog if installed, otherwise Verilator --binary --timing.
# Force one with REGRESS_SIM=iverilog|verilator.
regress:
	bash ./run_regress.sh

run_sbb01: obj_dir/Vsbb01_shift
	./obj_dir/Vsbb01_shift

obj_dir/Vsbb01_shift: ../rtl/include/proto_pkg.sv ../rtl/sbb01_shift/*.sv sbb01_tb.cpp
	$(VERILATOR) $(VERILATOR_FLAGS) \
		--top-module sbb01_shift \
		../rtl/include/proto_pkg.sv ../rtl/sbb01_shift/*.sv \
		sbb01_tb.cpp

run_sbb03: obj_dir/Vsbb03_seq
	./obj_dir/Vsbb03_seq

obj_dir/Vsbb03_seq: ../rtl/include/proto_pkg.sv ../rtl/sbb03_seq/*.sv sbb03_tb.cpp
	$(VERILATOR) $(VERILATOR_FLAGS) \
		--top-module sbb03_seq \
		../rtl/include/proto_pkg.sv ../rtl/sbb03_seq/*.sv \
		sbb03_tb.cpp

run_sbb05: obj_dir/Vsbb05_time
	./obj_dir/Vsbb05_time

obj_dir/Vsbb05_time: ../rtl/include/proto_pkg.sv ../rtl/sbb05_time/*.sv sbb05_tb.cpp
	$(VERILATOR) $(VERILATOR_FLAGS) \
		--top-module sbb05_time \
		../rtl/include/proto_pkg.sv ../rtl/sbb05_time/*.sv \
		sbb05_tb.cpp

run_sbb07: obj_dir/Vsbb07_host
	./obj_dir/Vsbb07_host

obj_dir/Vsbb07_host: ../rtl/include/proto_pkg.sv ../rtl/sbb07_host/*.sv sbb07_tb.cpp
	$(VERILATOR) $(VERILATOR_FLAGS) \
		--top-module sbb07_host \
		../rtl/include/proto_pkg.sv ../rtl/sbb07_host/*.sv \
		sbb07_tb.cpp

clean:
	rm -rf obj_dir
