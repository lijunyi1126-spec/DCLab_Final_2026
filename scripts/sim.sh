#!/usr/bin/env bash
# Usage: scripts/sim.sh <tb_top> "<rtl and tb files>" (run from the project root)
set -e
V=/c/AMDDesignTools/2026.1/Vivado/bin
TOP=$1
FILES=$2
mkdir -p sim/out
WORK=sim/out/xsim_$TOP
mkdir -p "$WORK"
ABS=$(pwd)
cd "$WORK"
SRC=""
for f in $FILES; do SRC="$SRC $ABS/$f"; done
"$V/xvlog.bat" --sv -nolog -i "$ABS/rtl/gen" $SRC > xvlog.log 2>&1 || { cat xvlog.log | grep -E "ERROR|WARNING" | head -40; exit 1; }
"$V/xelab.bat" -nolog -debug off -O3 --timescale 1ns/1ps $XELAB_ARGS "$TOP" -s "${TOP}_sim" > xelab.log 2>&1 || { grep -E "ERROR|WARNING" xelab.log | head -40; exit 1; }
cd "$ABS"
rm -rf xsim.dir
cp -r "$WORK/xsim.dir" . 2>/dev/null || true
cp rtl/gen/*.mem .
"$V/xsim.bat" "${TOP}_sim" -nolog -R $XSIM_ARGS 2>&1 | grep -vE "^(INFO|\*\*\*\*|  \*\*|source|# )" | tail -40
rm -rf xsim.dir .Xil xsim*.jou xsim*.log xsim*.pb rom_*.mem 2>/dev/null || true
