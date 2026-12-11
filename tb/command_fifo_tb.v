// =====================================================================
// command_fifo_tb.v — Self-checking test for the command FIFO
//
// The testbench keeps its own model of the queue (a plain array with a
// head index and a size). After EVERY clock cycle it compares the
// FIFO's flags, count and head entry with the model, so a wrong flag is
// caught in the cycle it happens, not later when data comes out wrong.
//
// Directed tests cover the cases the workflow asks for: empty, full,
// overflow, underflow, simultaneous read and write, and pointer wrap.
// A random test then mixes all of them for 3000 cycles.
// =====================================================================
`timescale 1ns/1ps
module command_fifo_tb;
    localparam WIDTH = 8, ADDR_W = 3, DEPTH = 1 << ADDR_W;

    reg              clk = 0, rst = 1;
    reg              wr_en = 0, rd_en = 0;
    reg  [WIDTH-1:0] wr_data = 0;
    wire [WIDTH-1:0] rd_data;
    wire             full, empty, overflow, underflow;
    wire [ADDR_W:0]  count;

    command_fifo #(.WIDTH(WIDTH), .ADDR_W(ADDR_W)) dut (
        .clk(clk), .rst(rst), .wr_en(wr_en), .wr_data(wr_data), .full(full), .overflow(overflow),
        .rd_en(rd_en), .rd_data(rd_data), .empty(empty), .underflow(underflow), .count(count));

    always #5 clk = ~clk;

    // ---------------- reference model ----------------
    reg [WIDTH-1:0] model [0:DEPTH-1];
    integer m_head = 0, m_size = 0;

    integer errors = 0, checks = 0, cycles = 0;
    integer n_wr = 0, n_rd = 0, n_ovf = 0, n_unf = 0, n_both = 0, n_full_both = 0;

    task fail(input [8*40-1:0] what);
        begin
            errors = errors + 1;
            if (errors <= 10) $display("  FAIL at cycle %0d: %0s", cycles, what);
        end
    endtask

    // One clock cycle with the given inputs. Checks the same-cycle outputs
    // (overflow / underflow / data being popped), then updates the model at
    // the clock edge, then checks flags and count against the model.
    task cycle(input w, input r, input [WIDTH-1:0] d);
        reg m_rd, m_wr;
        begin
            @(negedge clk);
            wr_en = w; rd_en = r; wr_data = d;
            #1;
            m_rd = r && (m_size > 0);
            m_wr = w && ((m_size < DEPTH) || m_rd);
            checks = checks + 2;
            if (overflow  !== (w && !m_wr))       fail("overflow flag");
            if (underflow !== (r && m_size == 0)) fail("underflow flag");
            if (m_rd) begin
                checks = checks + 1;
                if (rd_data !== model[m_head]) fail("data popped out of order");
            end
            if (w && !m_wr) n_ovf = n_ovf + 1;
            if (r && m_size == 0) n_unf = n_unf + 1;
            if (m_rd && m_wr) begin
                n_both = n_both + 1;
                if (m_size == DEPTH) n_full_both = n_full_both + 1;
            end
            @(posedge clk);
            // model update: write first (uses the old size), then read
            if (m_wr) begin model[(m_head + m_size) % DEPTH] = d; n_wr = n_wr + 1; end
            if (m_rd) begin m_head = (m_head + 1) % DEPTH; n_rd = n_rd + 1; end
            m_size = m_size + (m_wr ? 1 : 0) - (m_rd ? 1 : 0);
            #1;
            cycles = cycles + 1;
            checks = checks + 3;
            if (count !== m_size)            fail("count");
            if (empty !== (m_size == 0))     fail("empty flag");
            if (full  !== (m_size == DEPTH)) fail("full flag");
            if (m_size > 0) begin
                checks = checks + 1;
                if (rd_data !== model[m_head]) fail("head entry (show-ahead)");
            end
        end
    endtask

    task expect_state(input [8*40-1:0] what, input integer cnt, input e, input f);
        begin
            checks = checks + 1;
            if (count !== cnt || empty !== e || full !== f) begin
                errors = errors + 1;
                $display("  FAIL %0s: count=%0d empty=%b full=%b", what, count, empty, full);
            end
        end
    endtask

    integer i;
    reg [WIDTH-1:0] v;
    initial begin
        $dumpfile("sim/command_fifo_tb.vcd");
        $dumpvars(0, command_fifo_tb);
        $display("--- command_fifo_tb ---");
        #12 rst = 0; #1;

        // 1. after reset: empty, not full
        expect_state("after reset", 0, 1'b1, 1'b0);

        // 2. underflow: read an empty FIFO (must be ignored)
        cycle(0, 1, 8'h00);
        expect_state("after underflow", 0, 1'b1, 1'b0);

        // 3. one in, one out
        cycle(1, 0, 8'hA1);
        expect_state("one entry", 1, 1'b0, 1'b0);
        cycle(0, 1, 8'h00);
        expect_state("empty again", 0, 1'b1, 1'b0);

        // 4. fill it completely
        for (i = 0; i < DEPTH; i = i + 1) cycle(1, 0, 8'h10 + i);
        expect_state("full", DEPTH, 1'b0, 1'b1);

        // 5. overflow: two more writes must be dropped, contents untouched
        cycle(1, 0, 8'hEE);
        cycle(1, 0, 8'hEF);
        expect_state("still full after overflow", DEPTH, 1'b0, 1'b1);

        // 6. simultaneous read and write while FULL: stays full, nothing lost
        cycle(1, 1, 8'h77);
        expect_state("full after read+write", DEPTH, 1'b0, 1'b1);

        // 7. drain: values must come out in the order they went in
        //    (the model check inside cycle() verifies every popped value)
        for (i = 0; i < DEPTH; i = i + 1) cycle(0, 1, 8'h00);
        expect_state("drained", 0, 1'b1, 1'b0);

        // 8. simultaneous read and write while EMPTY: the write goes in,
        //    the read is an underflow (nothing to read yet)
        cycle(1, 1, 8'h55);
        expect_state("write+read on empty", 1, 1'b0, 1'b0);

        // 9. simultaneous read and write half full: count must not move
        for (i = 0; i < 3; i = i + 1) cycle(1, 0, 8'h60 + i);
        for (i = 0; i < 20; i = i + 1) cycle(1, 1, 8'h80 + i);
        expect_state("steady at 4 entries", 4, 1'b0, 1'b0);

        // 10. pointer wrap: push and pop 5 * DEPTH entries through a short queue
        for (i = 0; i < 5 * DEPTH; i = i + 1) begin
            cycle(1, 0, i[7:0]);
            cycle(0, 1, 8'h00);
        end
        while (m_size > 0) cycle(0, 1, 8'h00);
        expect_state("empty after wrap test", 0, 1'b1, 1'b0);

        // 11. reset in the middle clears everything
        for (i = 0; i < 5; i = i + 1) cycle(1, 0, 8'hC0 + i);
        @(negedge clk); wr_en = 0; rd_en = 0; rst = 1; #2;
        m_head = 0; m_size = 0;
        expect_state("reset while holding data", 0, 1'b1, 1'b0);
        @(negedge clk); rst = 0;

        // 12. random traffic. The write and read rates change every 250
        //     cycles so the FIFO spends time full, empty and in between.
        for (i = 0; i < 3000; i = i + 1) begin
            v = $random;
            case ((i / 250) % 4)
                0: cycle(($random & 3) != 0, ($random & 3) == 0, v);   // mostly writes
                1: cycle(($random & 3) == 0, ($random & 3) != 0, v);   // mostly reads
                2: cycle(1'b1, 1'b1, v);                                // both every cycle
                3: cycle($random & 1, $random & 1, v);                  // even mix
            endcase
        end

        $display("  %0d cycles: %0d writes, %0d reads, %0d overflows, %0d underflows,", cycles, n_wr, n_rd, n_ovf, n_unf);
        $display("  %0d simultaneous read+write (%0d of them while full)", n_both, n_full_both);
        if (errors == 0) $display("command_fifo_tb: PASS (%0d checks)", checks);
        else             $display("command_fifo_tb: FAIL (%0d of %0d checks failed)", errors, checks);
        $finish;
    end
endmodule