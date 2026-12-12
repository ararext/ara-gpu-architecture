// =====================================================================
// gpu_top_tb.v — System test for the Segment 4 GPU execution model
//
// The testbench plays the host. It pushes commands (kernel start
// addresses) into the two queues and then only watches:
//
//   Phase 1  idle       no command: nothing may run or change
//   Phase 2  two queues queue 0 gets add, double, clamp; queue 1 gets two
//                       snapshots. Round-robin must interleave them:
//                         add, snapD, double, snapE, clamp
//   Phase 3  late       one more snapshot after the GPU has gone idle.
//                       It follows a kernel that left lanes masked off,
//                       so it also proves that `start` re-enables them.
//   Phase 4  overflow   ten pushes in ten cycles into an 8-deep queue.
//                       Some must be dropped, the sticky error bit must
//                       be set, and every ACCEPTED command must still run.
//
// Checks: the order kernels actually ran in, the whole shared memory
// against the Python reference model, the number of kernels run against
// the number of pushes accepted, and the cycle accounting.
// =====================================================================
`timescale 1ns/1ps
module gpu_top_tb;
    parameter PROG   = "sim/kernels.hex";
    parameter DATA   = "programs/kernel_data.hex";
    parameter EXPECT = "sim/kernels.exp";

    localparam K_ADD = 8'd0, K_DOUBLE = 8'd8, K_CLAMP = 8'd16, K_SNAP_D = 8'd24, K_SNAP_E = 8'd32;

    reg         clk = 0, rst = 1;
    reg         q0_wr_en = 0, q1_wr_en = 0;
    reg  [7:0]  q0_wr_data = 0, q1_wr_data = 0;
    wire        q0_full, q1_full, busy, idle, done, cmd_dropped;
    wire        cmd_start, cmd_src, cmd_take, array_halted;
    wire [5:0]  cmd_addr, pc;
    wire [11:0] instr;
    wire [3:0]  mask, lane_we;
    wire [2:0]  ctrl_state;
    wire [15:0] cmd_count, cycle_cnt, instr_cnt, load_cnt, conflict_cnt;

    gpu_top #(.PROG_FILE(PROG), .DATA_FILE(DATA)) dut (
        .clk(clk), .rst(rst),
        .q0_wr_en(q0_wr_en), .q0_wr_data(q0_wr_data), .q0_full(q0_full),
        .q1_wr_en(q1_wr_en), .q1_wr_data(q1_wr_data), .q1_full(q1_full),
        .busy(busy), .idle(idle), .done(done), .cmd_count(cmd_count), .cmd_dropped(cmd_dropped),
        .cmd_start_dbg(cmd_start), .cmd_addr_dbg(cmd_addr), .cmd_src_dbg(cmd_src), .cmd_take_dbg(cmd_take),
        .ctrl_state_dbg(ctrl_state), .pc_dbg(pc), .instr_dbg(instr), .mask_dbg(mask), .lane_we_dbg(lane_we),
        .array_halted_dbg(array_halted),
        .cycle_cnt(cycle_cnt), .instr_cnt(instr_cnt), .load_cnt(load_cnt), .conflict_cnt(conflict_cnt));

    always #5 clk = ~clk;

    function [7:0] peek(input [7:0] a);
        case (a[1:0])
            2'd0: peek = dut.u_array.u_mem.g_bank[0].mem[a[7:2]];
            2'd1: peek = dut.u_array.u_mem.g_bank[1].mem[a[7:2]];
            2'd2: peek = dut.u_array.u_mem.g_bank[2].mem[a[7:2]];
            2'd3: peek = dut.u_array.u_mem.g_bank[3].mem[a[7:2]];
        endcase
    endfunction

    function [8*6-1:0] kname(input [5:0] a);
        case (a)
            6'd0:  kname = "add   ";  6'd8:  kname = "double";  6'd16: kname = "clamp ";
            6'd24: kname = "snap D";  6'd32: kname = "snap E";  default: kname = "?     ";
        endcase
    endfunction

    integer errors = 0;
    task pass_fail(input ok, input [8*64-1:0] what);
        begin
            if (ok) $display("  PASS: %0s", what);
            else begin $display("  FAIL: %0s", what); errors = errors + 1; end
        end
    endtask

    // ---------------- the log of what actually ran ----------------
    reg [5:0] ran_addr [0:63];
    reg       ran_src  [0:63];
    reg       src_q;
    integer   n_ran = 0, cyc = 0, t_start = 0, busy_cycles = 0;
    integer   pushed = 0, dropped = 0, activity = 0;

    always @(posedge clk) begin
        if (!rst) begin
            cyc = cyc + 1;
            if (busy) busy_cycles = busy_cycles + 1;
            if (cmd_take) src_q = cmd_src;                 // which queue this command came from
            if (cmd_start) begin
                ran_addr[n_ran] = cmd_addr; ran_src[n_ran] = src_q; t_start = cyc;
            end
            if (done) begin
                $display("    command %2d: queue %0d  kernel %s (address %2d)  %2d cycles in the array",
                         n_ran + 1, ran_src[n_ran], kname(ran_addr[n_ran]), ran_addr[n_ran], cyc - t_start - 2);
                n_ran = n_ran + 1;
            end
            if (q0_wr_en) begin if (dut.u_q0.overflow) dropped = dropped + 1; else pushed = pushed + 1; end
            if (q1_wr_en) begin if (dut.u_q1.overflow) dropped = dropped + 1; else pushed = pushed + 1; end
            if (|lane_we || !array_halted) activity = activity + 1;
        end
    end

    // Push up to one command into each queue in the same cycle.
    task push(input p0, input [7:0] d0, input p1, input [7:0] d1);
        begin
            @(negedge clk);
            q0_wr_en = p0; q0_wr_data = d0; q1_wr_en = p1; q1_wr_data = d1;
            @(negedge clk);
            q0_wr_en = 0; q1_wr_en = 0;
        end
    endtask

    task wait_idle;
        integer guard;
        begin
            guard = 0;
            repeat (2) @(negedge clk);
            while (!idle && guard < 2000) begin @(negedge clk); guard = guard + 1; end
            if (guard >= 2000) begin $display("  FAIL: TIMEOUT waiting for idle"); errors = errors + 1; end
        end
    endtask

    reg [7:0] exp_mem [0:255];
    reg [7:0] init_mem [0:255];
    integer a, mism, i;
    reg order_ok;

    initial begin
        $dumpfile("sim/gpu_top_tb.vcd");
        $dumpvars(0, gpu_top_tb);
        $readmemh(EXPECT, exp_mem);
        for (a = 0; a < 256; a = a + 1) init_mem[a] = 8'h00;
        $readmemh(DATA, init_mem);

        $display("=== GPU top: controller + scheduler + two command queues ===");
        repeat (2) @(negedge clk);
        rst = 0;

        // ---------------- Phase 1: idle ----------------
        repeat (20) @(negedge clk);
        mism = 0;
        for (a = 0; a < 256; a = a + 1) if (peek(a) !== init_mem[a]) mism = mism + 1;
        pass_fail(idle && !busy && activity == 0 && pc == 0 && mism == 0 && cmd_count == 0,
                  "idle with no commands: nothing runs, memory untouched");

        // ---------------- Phase 2: two queues, round-robin ----------------
        $display("  Phase 2: queue 0 <- add, double, clamp     queue 1 <- snap D, snap E");
        push(1, K_ADD,    1, K_SNAP_D);
        push(1, K_DOUBLE, 1, K_SNAP_E);
        push(1, K_CLAMP,  0, 8'd0);
        wait_idle;
        order_ok = (n_ran == 5)
                && ran_addr[0] == K_ADD    && ran_src[0] == 0
                && ran_addr[1] == K_SNAP_D && ran_src[1] == 1
                && ran_addr[2] == K_DOUBLE && ran_src[2] == 0
                && ran_addr[3] == K_SNAP_E && ran_src[3] == 1
                && ran_addr[4] == K_CLAMP  && ran_src[4] == 0;
        pass_fail(order_ok, "round-robin order: add, snap D, double, snap E, clamp");
        $display("    C = %0d %0d %0d %0d   D = %0d %0d %0d %0d   E = %0d %0d %0d %0d",
                 peek(8), peek(9), peek(10), peek(11), peek(12), peek(13), peek(14), peek(15),
                 peek(16), peek(17), peek(18), peek(19));
        pass_fail(mask !== 4'b1111, "clamp left some lanes masked off (set-up for phase 3)");

        // ---------------- Phase 3: a late command ----------------
        $display("  Phase 3: one late command after the GPU went idle: queue 1 <- snap D");
        repeat (10) @(negedge clk);
        push(0, 8'd0, 1, K_SNAP_D);
        wait_idle;
        pass_fail(n_ran == 6 && ran_addr[5] == K_SNAP_D, "late command wakes the controller from IDLE");
        pass_fail(peek(12) == peek(8) && peek(13) == peek(9) && peek(14) == peek(10) && peek(15) == peek(11),
                  "start re-enabled every lane: all four D values were copied");

        // whole-memory comparison (the reference model ran the same six kernels)
        mism = 0;
        for (a = 0; a < 256; a = a + 1)
            if (peek(a) !== exp_mem[a]) begin
                mism = mism + 1;
                if (mism <= 8) $display("  FAIL: mem[%0d] = %0d, reference model says %0d", a, peek(a), exp_mem[a]);
            end
        pass_fail(mism == 0, "all 256 memory bytes match the reference model");
        pass_fail(!cmd_dropped && dropped == 0, "no command was dropped so far");

        // ---------------- Phase 4: overflow ----------------
        $display("  Phase 4: ten pushes in ten cycles into the 8-deep queue 1");
        @(negedge clk);
        for (i = 0; i < 10; i = i + 1) begin
            q1_wr_en = 1; q1_wr_data = K_SNAP_D;
            @(negedge clk);
        end
        q1_wr_en = 0;
        wait_idle;
        $display("    pushes accepted in total: %0d, dropped: %0d, kernels run: %0d", pushed, dropped, n_ran);
        pass_fail(dropped > 0 && cmd_dropped, "overflow detected and remembered in cmd_dropped");
        pass_fail(n_ran == pushed && cmd_count == pushed, "every accepted command ran exactly once");
        mism = 0;
        for (a = 0; a < 256; a = a + 1) if (peek(a) !== exp_mem[a]) mism = mism + 1;
        pass_fail(mism == 0, "memory still matches after the overflow burst");

        // ---------------- accounting ----------------
        // Overhead per kernel: FETCH, LOAD, one RUN cycle to notice the HALT, DONE.
        $display("  GPU totals: %0d kernels, %0d cycles in the array, %0d cycles busy, overhead %0d per kernel",
                 n_ran, cycle_cnt, busy_cycles, (busy_cycles - cycle_cnt) / n_ran);
        pass_fail(cycle_cnt == instr_cnt + load_cnt + conflict_cnt, "array cycles == instructions + loads + conflicts");
        pass_fail(busy_cycles == cycle_cnt + 4 * n_ran, "busy cycles == array cycles + 4 per kernel");

        if (errors == 0) $display("=== GPU TOP TESTBENCH: ALL TESTS PASSED ===");
        else             $display("=== GPU TOP TESTBENCH: %0d FAILURE(S) ===", errors);
        $finish;
    end
endmodule