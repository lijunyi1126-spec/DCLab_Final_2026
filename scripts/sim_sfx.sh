#!/usr/bin/env bash
# snooker_sfx vs tools/sfx_model.py, bit-exact (run from the project root, Git Bash).
#   bash scripts/sim_sfx.sh      -> must print "PASS: RTL matches the golden model bit-exactly"
set -e
V=/c/AMDDesignTools/2026.1/Vivado/bin
ABS=$(pwd)
W=sim/out/xsim_sfx_real
rm -rf "$W"; mkdir -p "$W"; cd "$W"
python -I "$ABS/tools/sfx_model.py" consts
python -I "$ABS/tools/sfx_model.py" vectors
"$V/xvlog.bat" -nolog -i . "$ABS/rtl/snooker_sfx.v" "$ABS/sim/tb_snooker_sfx.v" > xvlog.log 2>&1 || { grep ERROR xvlog.log; exit 1; }
"$V/xelab.bat" -nolog -debug off -O3 tb_snooker_sfx -s s > xelab.log 2>&1 || { grep ERROR xelab.log; exit 1; }
"$V/xsim.bat" s -nolog -R 2>&1 | grep tb_snooker_sfx
python -I "$ABS/sim/sfx_real/compare_rtl.py"
cmp -s sfx_consts.vh "$ABS/rtl/gen/sfx_consts.vh" || echo "NOTE: rtl/gen/sfx_consts.vh differs from the model; regenerate it: (cd rtl/gen && python ../../tools/sfx_model.py consts)"
