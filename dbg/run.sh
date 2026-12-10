#!/bin/bash
L=$PDK_ROOT/gf180mcuD/libs.ref/gf180mcu_fd_sc_mcu7t5v0/verilog
echo "@@MODEL"
for c in icgtp_func icgtp_1 dffq_func dffq_1; do awk "/^ *module gf180mcu_fd_sc_mcu7t5v0__$c[ (]/,/^ *endmodule/" $L/gf180mcu_fd_sc_mcu7t5v0.v | head -70; done
grep -n "timescale\|UNIT_DELAY" $L/*.v | sort | uniq -c | sort -rn | head -5
grep -n "primitive" $L/primitives.v | head -20
N=$(ls tt_submission/*.v | head -1)
echo "@@ICG"; grep -n "icgtp" -A8 $N | head -40
