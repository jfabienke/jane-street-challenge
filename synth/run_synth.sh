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
echo "--- [2/2] Synthesizing SBB-03 (Sequencer & Branch Engine) ---"
yosys -s synth/synth_sbb03.ys | tee synth/logs/synth_sbb03.log

echo ""
echo "========================================================"
echo " Synthesis Run Complete"
echo "========================================================"
