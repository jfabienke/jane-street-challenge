#!/usr/bin/env bash
set -e

echo "========================================================"
echo " Starting Yosys Synthesis against IHP SG13G2 (130nm)"
echo "========================================================"

mkdir -p synth/logs

echo ""
echo "--- [1/2] Synthesizing SBB-01 (Serialization & Shift Datapath) ---"
yosys -s synth/synth_sbb01.ys | tee synth/logs/synth_sbb01.log

echo ""
echo "--- [2/3] Synthesizing SBB-03 (Sequencer & Branch Engine) ---"
yosys -s synth/synth_sbb03.ys | tee synth/logs/synth_sbb03.log

echo ""
echo "--- [3/4] Synthesizing SBB-05 (Timing, Pacing & Fractional-N Baud) ---"
yosys -s synth/synth_sbb05.ys | tee synth/logs/synth_sbb05.log

echo ""
echo "--- [4/4] Synthesizing SBB-07 (DPU Bridge, Host Bus & CSR Subsystem) ---"
yosys -s synth/synth_sbb07.ys | tee synth/logs/synth_sbb07.log

echo ""
echo "========================================================"
echo " Synthesis Run Complete"
echo "========================================================"
