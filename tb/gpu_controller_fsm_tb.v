// =====================================================================
// gpu_controller_fsm_tb.v — Unit test for the controller FSM
//
// The scheduler and the PE array are replaced by a few lines of
// testbench code, so each transition can be forced on purpose:
//   * fake array: drops `halted` when it sees `start`, and raises it
//     again after `kernel_len` cycles;
//   * fake scheduler: `cmd_valid` / `cmd_addr` are plain registers.
// The testbench records every state transition it sees and, at the end,
// requires that all eight possible transitions were exercised.
// =====================================================================
`timescale 1ns/1ps
module gpu_controller_fsm_tb;
    localparam S_IDLE = 0, S_FETCH = 1, S_LOAD = 2, S_RUN = 3, S_DONE = 4;

    reg         clk = 0, rst = 1;
    reg         cmd_valid = 0;
    reg  [5:0]  cmd_addr = 0;
    wire        cmd_take, start, busy, done;
    wire [5:0]  start_addr;
    wire [15:0] cmd_count;
    wire [2:0]  state;

    // ---- fake PE array ----
    reg         halted = 1;
    integer     kernel_len = 3, run_left = 0;
    always @(posedge clk) begin
        if (rst) begin halted <= 1; run_left <= 0; end
        else if (start && halted) begin halted <= 0; run_left <= kernel_len; end
        else if (!halted) begin
            if (run_left <= 1) halted <= 1;
            run_left <= run_left - 1;
        end
    end

    gpu_controller_fsm #(.ADDR_W(6)) dut (.clk(clk), .rst(rst),
        .cmd_valid(cmd_valid), .cmd_addr(cmd_addr), .cmd_take(cmd_take),
        .start(start), .start_addr(start_addr), .array_halted(halted),
        .busy(busy), .done(done), .cmd_count(cmd_count), .state_dbg(state));

    always #5 clk = ~clk;

    integer errors = 0, checks = 0;
    task check(input [8*48-1:0] what, input ok);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("  FAIL: %0s (state %0d)", what, state); end
        end
    endtask

    // ---- transition coverage: seen[from][to] ----
    reg [4:0] seen [0:4];
    reg [2:0] prev;
    integer   takes = 0, starts = 0, dones = 0, a, b, covered;
    initial begin for (a = 0; a < 5; a = a + 1) seen[a] = 0; end
    always @(posedge clk) begin
        if (!rst) begin
            if (cmd_take) takes  = takes + 1;
            if (start)    starts = starts + 1;
            if (done)     dones  = dones + 1;
        end
    end
    always @(negedge clk) begin
        if (!rst && prev <= 4 && state <= 4) seen[prev][state] = 1'b1;
        prev = state;
    end

    task wait_state(input [2:0] s);
        integer guard;
        begin
            guard = 0;
            while (state !== s && guard < 100) begin @(negedge clk); guard = guard + 1; end
            if (guard >= 100) begin errors = errors + 1; $display("  FAIL: never reached state %0d", s); end
        end
    endtask

    initial begin
        $dumpfile("sim/gpu_controller_fsm_tb.vcd");
        $dumpvars(0, gpu_controller_fsm_tb);
        prev = 0;
        #12 rst = 0;
        $display("--- gpu_controller_fsm_tb ---");

        // 1. no command: stays in IDLE and does nothing
        repeat (5) @(negedge clk);
        check("idle with no command", state == S_IDLE && !busy && !start && !cmd_take);

        // 2. one command, checked state by state
        cmd_addr = 6'd24; cmd_valid = 1;
        @(negedge clk);
        check("IDLE -> FETCH", state == S_FETCH);
        check("FETCH pops the command", cmd_take === 1'b1 && start === 1'b0);
        @(negedge clk);
        cmd_valid = 0;                                   // the FIFO is now empty
        check("FETCH -> LOAD", state == S_LOAD);
        check("LOAD pulses start with the address", start === 1'b1 && start_addr === 6'd24 && !cmd_take);
        @(negedge clk);
        check("LOAD -> RUN", state == S_RUN);
        check("start is one cycle only", start === 1'b0);
        check("RUN waits while the array is working", !halted && busy);
        @(negedge clk);
        check("still RUN", state == S_RUN);
        wait_state(S_DONE);
        check("RUN -> DONE when the array halts", halted && done === 1'b1);
        check("count not yet updated in DONE", cmd_count == 0);
        @(negedge clk);
        check("DONE -> IDLE", state == S_IDLE && !busy && !done);
        check("one kernel counted", cmd_count == 1);

        // 3. a command that arrives while busy waits for IDLE
        kernel_len = 6;
        cmd_addr = 6'd8; cmd_valid = 1;
        wait_state(S_LOAD);
        cmd_addr = 6'd16;                                // next command is now at the head
        wait_state(S_RUN);
        repeat (3) begin
            @(negedge clk);
            check("busy: next command is not taken", !cmd_take && !start);
        end
        check("address was latched in FETCH", start_addr === 6'd8);
        wait_state(S_DONE);
        // 4. back to back: the waiting command starts right after
        wait_state(S_LOAD);
        check("second command starts with its own address", start_addr === 6'd16);
        cmd_valid = 0;
        wait_state(S_IDLE);
        check("three kernels counted", cmd_count == 3);

        // 5. the command vanishes between IDLE and FETCH: no start
        kernel_len = 2;
        cmd_valid = 1;
        @(negedge clk);
        check("in FETCH", state == S_FETCH);
        cmd_valid = 0; #1;
        check("no command: nothing popped", cmd_take === 1'b0);
        @(negedge clk);
        check("FETCH -> IDLE without starting", state == S_IDLE && !start);
        check("count unchanged", cmd_count == 3);

        // 6. shortest possible kernel (a lone HALT)
        kernel_len = 1; cmd_addr = 6'd32; cmd_valid = 1;
        wait_state(S_FETCH); @(negedge clk); cmd_valid = 0;
        wait_state(S_IDLE);
        check("one-instruction kernel completes", cmd_count == 4);

        // 7. reset in the middle of a kernel
        kernel_len = 20; cmd_valid = 1;
        wait_state(S_RUN);
        cmd_valid = 0;
        @(negedge clk); rst = 1; #2;
        check("reset returns to IDLE", state == S_IDLE && cmd_count == 0 && !start);
        @(negedge clk); rst = 0;

        // 8. bookkeeping: one take, one start and one done per kernel
        check("takes == starts == dones", takes == starts && starts == dones + 1 && dones == 4);

        // 9. every transition of the FSM was exercised
        covered = seen[S_IDLE][S_IDLE] + seen[S_IDLE][S_FETCH] + seen[S_FETCH][S_LOAD] + seen[S_FETCH][S_IDLE]
                + seen[S_LOAD][S_RUN]  + seen[S_RUN][S_RUN]    + seen[S_RUN][S_DONE]   + seen[S_DONE][S_IDLE];
        $display("  transitions exercised: %0d of 8", covered);
        check("all 8 transitions exercised", covered == 8);

        if (errors == 0) $display("gpu_controller_fsm_tb: PASS (%0d checks)", checks);
        else             $display("gpu_controller_fsm_tb: FAIL (%0d of %0d checks failed)", errors, checks);
        $finish;
    end
endmodule