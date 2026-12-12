// =====================================================================
// pe_array_tb.v — System test for the Segment 3 PE array
//
// Runs one program to HALT and checks:
//   1. the whole 256-byte shared memory against the image produced by
//      the Python reference model (tools/simd_ref.py), byte for byte;
//   2. the counter invariant  cycles = instructions + loads + conflicts;
//   3. the expected cycle and conflict counts, when given.
// With TRACE=1 it prints one line per clock cycle, which is the
// "all lanes active in the same cycle" evidence for the checkpoint.
// The mask column (Segment 4) shows which lanes are active in that cycle.
// MASK in the trace is any of MALL / MEQ / MLT / MINV (they share opcode E).
//
// Parameters (override with -Ppe_array_tb.NAME=... like pipeline_tb):
//   NAME, PROG (program hex), DATA (initial memory), EXPECT (golden memory),
//   LANES, PCW (PC width), EXP_CYCLES / EXP_CONFLICTS (-1 = do not check),
//   SHOW (first of four result addresses to print), TRACE (0/1)
// =====================================================================
`timescale 1ns/1ps
module pe_array_tb;
    parameter NAME          = "vector_add";
    parameter PROG          = "sim/vector_add.hex";
    parameter DATA          = "programs/vec_data.hex";
    parameter EXPECT        = "sim/vector_add.exp";
    parameter LANES         = 4;
    parameter PCW           = 4;
    parameter EXP_CYCLES    = -1;
    parameter EXP_CONFLICTS = -1;
    parameter SHOW          = 8;
    parameter TRACE         = 1;

    reg  clk = 0, rst = 1;
    wire halted;
    wire [15:0] cycle_cnt, instr_cnt, load_cnt, conflict_cnt;
    wire [PCW-1:0]      pc;
    wire [11:0]         instr;
    wire [LANES*32-1:0] regs;
    wire [LANES*8-1:0]  alu;
    wire [LANES-1:0]    lane_we, mem_req, mem_grant, mask;

    pe_array #(.N_LANES(LANES), .PC_WIDTH(PCW), .PROG_FILE(PROG), .DATA_FILE(DATA)) dut (
        .clk(clk), .rst(rst), .start(1'b0), .start_addr({PCW{1'b0}}), .halted(halted),
        .cycle_cnt(cycle_cnt), .instr_cnt(instr_cnt), .load_cnt(load_cnt), .conflict_cnt(conflict_cnt),
        .pc_dbg(pc), .instr_dbg(instr), .regs_dbg(regs), .alu_dbg(alu),
        .lane_we_dbg(lane_we), .mem_req_dbg(mem_req), .mem_grant_dbg(mem_grant), .mask_dbg(mask));

    always #5 clk = ~clk;

    // Testbench-only backdoor into the four memory banks.
    function [7:0] peek(input [7:0] a);
        case (a[1:0])
            2'd0: peek = dut.u_mem.g_bank[0].mem[a[7:2]];
            2'd1: peek = dut.u_mem.g_bank[1].mem[a[7:2]];
            2'd2: peek = dut.u_mem.g_bank[2].mem[a[7:2]];
            2'd3: peek = dut.u_mem.g_bank[3].mem[a[7:2]];
        endcase
    endfunction

    function [8*4-1:0] mnemonic(input [3:0] op);
        case (op)
            4'h0: mnemonic = "NOP ";  4'h1: mnemonic = "ADD ";  4'h2: mnemonic = "SUB ";
            4'h3: mnemonic = "MUL ";  4'h4: mnemonic = "AND ";  4'h5: mnemonic = "OR  ";
            4'h6: mnemonic = "XOR ";  4'h7: mnemonic = "SHL ";  4'h8: mnemonic = "SHR ";
            4'h9: mnemonic = "CMP ";  4'hA: mnemonic = "MOVI";  4'hB: mnemonic = "LID ";
            4'hC: mnemonic = "LD  ";  4'hD: mnemonic = "ST  ";  4'hE: mnemonic = "MASK";
            4'hF: mnemonic = "HALT";
            default: mnemonic = "??? ";
        endcase
    endfunction

    reg [7:0] exp_mem [0:255];
    integer errors = 0, mism = 0, a, l, cyc = 0;

    // One trace line per cycle. At the rising edge the registers have not
    // updated yet, so these are the values that were valid DURING the cycle.
    always @(posedge clk) begin
        if (!rst && !halted) begin
            cyc = cyc + 1;
            if (TRACE) begin
                $write("  %3d  %2d  %03h %s  %b  %b  %b  %b  |", cyc, pc, instr, mnemonic(instr[11:8]),
                       mask, mem_req, mem_grant, lane_we);
                for (l = 0; l < LANES; l = l + 1) $write(" %4d", alu[l*8 +: 8]);
                $write("\n");
            end
        end
    end

    task pass_fail(input ok, input [8*60-1:0] what);
        begin
            if (ok) $display("  PASS: %0s", what);
            else begin $display("  FAIL: %0s", what); errors = errors + 1; end
        end
    endtask

    initial begin
        $dumpfile({"sim/pe_array_", NAME, ".vcd"});
        $dumpvars(0, pe_array_tb);
        $readmemh(EXPECT, exp_mem);

        $display("=== SIMD PE array: %0s  (%0d lane%0s) ===", NAME, LANES, LANES == 1 ? "" : "s");
        if (TRACE) begin
            $display("  cyc  pc  instr      mask  req   gnt   we   | ALU output of lane 0..%0d", LANES - 1);
        end

        repeat (2) @(negedge clk);
        rst = 0;
        wait (halted == 1'b1 || cycle_cnt > 500);
        @(posedge clk); #1;

        if (!halted) begin
            $display("  FAIL: TIMEOUT, the array never halted"); errors = errors + 1;
        end

        // 1. whole-memory comparison against the reference model
        for (a = 0; a < 256; a = a + 1)
            if (peek(a) !== exp_mem[a]) begin
                mism = mism + 1;
                if (mism <= 8) $display("  FAIL: mem[%0d] = %0d, reference model says %0d", a, peek(a), exp_mem[a]);
            end
        if (mism != 0) errors = errors + 1;
        else $display("  PASS: all 256 memory bytes match the reference model");

        $display("  result mem[%0d..%0d] = %0d %0d %0d %0d", SHOW, SHOW + 3,
                 peek(SHOW), peek(SHOW + 1), peek(SHOW + 2), peek(SHOW + 3));

        // 2. counters
        $display("  SIMD %0s: lanes=%0d cycles=%0d instructions=%0d loads=%0d conflict_cycles=%0d",
                 NAME, LANES, cycle_cnt, instr_cnt, load_cnt, conflict_cnt);
        pass_fail(cycle_cnt == instr_cnt + load_cnt + conflict_cnt, "cycles == instructions + loads + conflicts");
        if (EXP_CYCLES    >= 0) pass_fail(cycle_cnt    == EXP_CYCLES,    "cycle count is the expected value");
        if (EXP_CONFLICTS >= 0) pass_fail(conflict_cnt == EXP_CONFLICTS, "conflict count is the expected value");

        if (errors == 0) $display("=== PE ARRAY TESTBENCH [%0s]: ALL TESTS PASSED ===", NAME);
        else             $display("=== PE ARRAY TESTBENCH [%0s]: %0d FAILURE(S) ===", NAME, errors);
        $finish;
    end
endmodule