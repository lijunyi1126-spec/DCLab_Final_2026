#!/usr/bin/env bash
# Runs all cue-box and turntable-aim testbenches (xsim via scripts/sim.sh). Usage: scripts/sim_cue_box.sh   (from the project root)
# Each testbench prints "<NAME>_DONE errors=N"; the script fails if any N != 0 or a DONE line is missing.
set -u
cd "$(dirname "$0")/.."
PKG="rtl/gen/snooker_gen_pkg.sv rtl/snooker_pkg.sv"
run() {
  local top=$1 files=$2 tag=$3
  local out
  out=$(bash scripts/sim.sh "$top" "$files" 2>&1)
  echo "$out" | grep -E "FAIL|ok  |_DONE|ERROR" 
  echo "$out" | grep -q "${tag}_DONE errors=0" || { echo "== $top FAILED"; FAILED=1; }
}
FAILED=0
run tb_btn_debounce "rtl/btn_debounce.sv sim/tb_btn_debounce.sv" TB_BTN_DEBOUNCE
run tb_btn_repeat   "rtl/btn_repeat.sv sim/tb_btn_repeat.sv" TB_BTN_REPEAT
run tb_spin_select  "rtl/spin_select.sv sim/tb_spin_select.sv" TB_SPIN_SELECT
run tb_shot_flow    "$PKG rtl/btn_debounce.sv rtl/spin_select.sv rtl/shot_gate.sv rtl/cue_controller.sv rtl/shot_report.sv sim/tb_shot_flow.sv" TB_SHOT_FLOW
run tb_ps2_mouse    "rtl/ps2_mouse.sv sim/tb_ps2_mouse.sv" TB_PS2_MOUSE
run tb_aim          "$PKG rtl/aim_accum.sv rtl/cue_controller.sv rtl/uart_tx.sv rtl/aim_report.sv sim/tb_aim.sv" TB_AIM
run tb_cam_track    "$PKG rtl/rom_sync.sv rtl/mul_pipe.sv rtl/cordic_core.sv rtl/cordic_arb.sv rtl/camera_proj.sv sim/tb_cam_track.sv" TB_CAM_TRACK
if [ $FAILED = 0 ]; then echo "ALL CUE-BOX TESTBENCHES PASSED"; else echo "SOME CUE-BOX TESTBENCHES FAILED"; exit 1; fi
