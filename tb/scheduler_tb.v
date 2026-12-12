// =====================================================================
// scheduler_tb.v — Unit test for the round-robin scheduler
// The two "queues" are faked with a few registers, so every situation
// can be set up directly.
// =====================================================================
`timescale 1ns/1ps
module scheduler_tb;
    reg        clk = 0, rst = 1;
    reg        q0_empty = 1, q1_empty = 1, cmd_take = 0;
    reg  [7:0] q0_data = 8'hA0, q1_data = 8'hB1;
    wire       q0_pop, q1_pop, cmd_valid, cmd_src, last;
    wire [7:0] cmd_data;

    scheduler #(.WIDTH(8)) dut (.clk(clk), .rst(rst),
        .q0_empty(q0_empty), .q0_data(q0_data), .q0_pop(q0_pop),
        .q1_empty(q1_empty), .q1_data(q1_data), .q1_pop(q1_pop),
        .cmd_valid(cmd_valid), .cmd_data(cmd_data), .cmd_src(cmd_src),
        .cmd_take(cmd_take), .last_dbg(last));

    always #5 clk = ~clk;

    integer errors = 0, checks = 0, i;
    task check(input [8*44-1:0] what, input ok);
        begin
            checks = checks + 1;
            if (!ok) begin errors = errors + 1; $display("  FAIL: %0s", what); end
        end
    endtask

    // Set the queue states, look at the choice, then take it (or not).
    task offer(input e0, input e1, input take);
        begin
            @(negedge clk);
            q0_empty = e0; q1_empty = e1; cmd_take = take;
            #1;
        end
    endtask
    task clock; begin @(posedge clk); #1; cmd_take = 0; end endtask

    initial begin
        $dumpfile("sim/scheduler_tb.vcd");
        $dumpvars(0, scheduler_tb);
        #12 rst = 0;
        $display("--- scheduler_tb ---");

        // 1. nothing queued
        offer(1, 1, 0);
        check("both empty: no command offered", cmd_valid === 1'b0);
        offer(1, 1, 1);
        check("take with nothing queued pops nothing", q0_pop === 1'b0 && q1_pop === 1'b0);
        clock;
        check("take with nothing queued keeps `last`", last === 1'b1);

        // 2. only one queue has work
        offer(0, 1, 1);
        check("only queue 0: offers queue 0", cmd_valid && cmd_src === 1'b0 && cmd_data === 8'hA0);
        check("only queue 0: pops queue 0 only", q0_pop === 1'b1 && q1_pop === 1'b0);
        clock;
        offer(1, 0, 1);
        check("only queue 1: offers queue 1", cmd_valid && cmd_src === 1'b1 && cmd_data === 8'hB1);
        check("only queue 1: pops queue 1 only", q0_pop === 1'b0 && q1_pop === 1'b1);
        clock;

        // 3. both have work: strict alternation, starting with the one not served last
        offer(0, 0, 0);
        check("both, last = 1: queue 0 is next", cmd_src === 1'b0);
        check("no take: nothing popped", q0_pop === 1'b0 && q1_pop === 1'b0);
        for (i = 0; i < 6; i = i + 1) begin
            offer(0, 0, 1);
            check("both busy: alternates 0,1,0,1,...", cmd_src === i[0]);
            check("both busy: pops the offered queue", q0_pop === ~i[0] && q1_pop === i[0]);
            clock;
        end

        // 4. a queue that was just served does not block the other one
        offer(0, 1, 1); clock;                 // serve queue 0 (queue 1 empty)
        offer(0, 1, 1);
        check("queue 0 again while queue 1 is empty", cmd_src === 1'b0 && q0_pop === 1'b1);
        clock;
        offer(0, 0, 0);
        check("queue 1 goes first once it has work", cmd_src === 1'b1);

        // 5. waiting does not change the choice
        offer(0, 0, 0); clock;
        offer(0, 0, 0);
        check("choice is stable while not taken", cmd_src === 1'b1);

        // 6. reset
        @(negedge clk); rst = 1; #2;
        check("reset: queue 0 will be first", last === 1'b1);

        if (errors == 0) $display("scheduler_tb: PASS (%0d checks)", checks);
        else             $display("scheduler_tb: FAIL (%0d of %0d checks failed)", errors, checks);
        $finish;
    end
endmodule