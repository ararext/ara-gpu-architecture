#!/usr/bin/env bash
# run_tests.sh — assemble programs and run the whole regression suite.
# Run from the project root:   bash run_tests.sh
set -u
cd "$(dirname "$0")"

SRC="rtl/alu.v rtl/register_file.v rtl/program_counter.v rtl/instruction_memory.v \
rtl/control_unit.v rtl/cpu_top.v rtl/cpu_pipelined.v"
# Segment 3 reuses the Segment 1 modules and adds four files. Segment 4 adds the mask register.
SRC3="rtl/alu.v rtl/register_file.v rtl/program_counter.v rtl/instruction_memory.v \
rtl/control_unit.v rtl/shared_memory.v rtl/thread_mask_reg.v rtl/pe_lane.v rtl/dispatch_unit.v rtl/pe_array.v"
# Segment 4 top level: the array plus FIFOs, scheduler and controller.
SRC4="$SRC3 rtl/command_fifo.v rtl/scheduler.v rtl/gpu_controller_fsm.v rtl/gpu_top.v"
KERNELS="k_add k_double k_clamp k_snap_d k_snap_e"
FAILED=0

run() {   # run <title> <iverilog args...>
    local title="$1"; shift
    iverilog -g2012 -o sim/_run.vvp "$@" || { echo "COMPILE ERROR: $title"; FAILED=1; return; }
    local out; out=$(vvp sim/_run.vvp 2>&1 | grep -v "Not enough words")
    echo "$out" | grep -E "===|PASS|FAIL|CPU|single|pipelined|Program|SIMD|result|cycles:|simultaneous|Phase|command |GPU totals|transitions|C = "  # show the interesting lines
    echo "$out" | grep -qE "FAIL|FAILURE|TIMEOUT" && FAILED=1
    echo
}

simd() {  # simd <name> <data.hex> <lanes> <pc width> <expected cycles> <expected conflicts> <result address>
    python3 tools/simd_ref.py "sim/$1.hex" "$2" "$3" "sim/$1.exp" > /dev/null || { echo "REFERENCE MODEL ERROR: $1"; FAILED=1; return; }
    run "PE array: $1" $SRC3 tb/pe_array_tb.v \
        -Ppe_array_tb.NAME=\"$1\" -Ppe_array_tb.PROG=\"sim/$1.hex\" -Ppe_array_tb.DATA=\"$2\" \
        -Ppe_array_tb.EXPECT=\"sim/$1.exp\" -Ppe_array_tb.LANES=$3 -Ppe_array_tb.PCW=$4 \
        -Ppe_array_tb.EXP_CYCLES=$5 -Ppe_array_tb.EXP_CONFLICTS=$6 -Ppe_array_tb.SHOW=$7 \
        -Ppe_array_tb.TRACE=0
}

echo "##### Assembling programs #####"
python3 tools/asm.py programs/segment1.asm      sim/program.hex
python3 tools/asm.py programs/hazard_chain.asm  sim/hazard_chain.hex
python3 tools/asm.py programs/independent.asm   sim/independent.hex
for p in vector_add scale_add bank_conflict scalar_vector_add \
         masked_add abs_diff masked_conflict mask_none $KERNELS; do
    python3 tools/asm.py programs/$p.asm sim/$p.hex
done
# One ROM image holding all five kernels, 8 instructions apart.
python3 tools/pack_kernels.py sim/kernels.hex 8 $(for k in $KERNELS; do echo sim/$k.hex; done)
echo

echo "##### Segment 1 unit + integration tests #####"
run "ALU"           rtl/alu.v tb/alu_tb.v
run "Register file" rtl/register_file.v tb/register_file_tb.v
run "Single-cycle CPU" $SRC tb/cpu_tb.v

echo "##### Segment 2 pipeline tests (4 CPUs side by side per program) #####"
run "segment1 program" $SRC tb/pipeline_tb.v \
    -Ppipeline_tb.NAME=\"segment1\" -Ppipeline_tb.PROG=\"sim/program.hex\" \
    -Ppipeline_tb.E0=10 -Ppipeline_tb.E1=5 -Ppipeline_tb.E2=50 -Ppipeline_tb.E3=5 \
    -Ppipeline_tb.HAS_HAZARDS=1
run "hazard_chain" $SRC tb/pipeline_tb.v \
    -Ppipeline_tb.NAME=\"hazard_chain\" -Ppipeline_tb.PROG=\"sim/hazard_chain.hex\" \
    -Ppipeline_tb.E0=7 -Ppipeline_tb.E1=21 -Ppipeline_tb.E2=14 -Ppipeline_tb.E3=27 \
    -Ppipeline_tb.HAS_HAZARDS=1
run "independent" $SRC tb/pipeline_tb.v \
    -Ppipeline_tb.NAME=\"independent\" -Ppipeline_tb.PROG=\"sim/independent.hex\" \
    -Ppipeline_tb.E0=9 -Ppipeline_tb.E1=3 -Ppipeline_tb.E2=1 -Ppipeline_tb.E3=1 \
    -Ppipeline_tb.HAS_HAZARDS=0

echo "##### Segment 3 unit tests #####"
run "Shared memory" rtl/shared_memory.v tb/shared_memory_tb.v
run "PE lane"       rtl/alu.v rtl/register_file.v rtl/pe_lane.v tb/pe_lane_tb.v

echo "##### Segment 3 PE array (RTL memory vs Python reference model) #####"
#    name              initial memory            lanes pcw cycles conflicts show
simd vector_add        programs/vec_data.hex     4     4   8      0         8
simd scale_add         programs/vec_data.hex     4     4   10     0         8
simd bank_conflict     programs/gather_data.hex  4     4   15     6         15
simd scalar_vector_add programs/vec_data.hex     1     5   25     0         8

echo "##### Segment 4 lane masking #####"
run "Mask register" rtl/thread_mask_reg.v tb/thread_mask_reg_tb.v
#    name              initial memory             lanes pcw cycles conflicts show
simd masked_add        programs/masked_data.hex   4     4   11     0         8
simd abs_diff          programs/absdiff_data.hex  4     4   12     0         8
simd masked_conflict   programs/gather_data.hex   4     4   12     1         13
simd mask_none         programs/masked_data.hex   4     4   12     0         8

echo "##### Segment 4 command FIFO #####"
run "Command FIFO" rtl/command_fifo.v tb/command_fifo_tb.v

echo "##### Segment 4 scheduler + controller #####"
run "Scheduler"      rtl/scheduler.v tb/scheduler_tb.v
run "Controller FSM" rtl/gpu_controller_fsm.v tb/gpu_controller_fsm_tb.v

echo "##### Segment 4 GPU top (two queues -> scheduler -> controller -> PE array) #####"
# The reference model runs the kernels in the order round-robin must produce:
#   add(0)  snap D(24)  double(8)  snap E(32)  clamp(16)  snap D(24)
python3 tools/simd_ref.py sim/kernels.hex programs/kernel_data.hex 4 sim/kernels.exp 0 24 8 32 16 24 > /dev/null \
    || { echo "REFERENCE MODEL ERROR: kernels"; FAILED=1; }
run "GPU top" $SRC4 tb/gpu_top_tb.v

rm -f sim/_run.vvp
if [ "$FAILED" -eq 0 ]; then echo "########## ALL SUITES PASSED ##########"; else echo "########## SOMETHING FAILED ##########"; exit 1; fi