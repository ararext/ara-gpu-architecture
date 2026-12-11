// =====================================================================
// thread_mask_reg_tb.v — Unit test for the lane mask register
// =====================================================================
`timescale 1ns/1ps
module thread_mask_reg_tb;
    reg        clk = 0, rst = 1;
    reg        mask_en = 0;
    reg  [1:0] mask_fn = 0;
    reg  [3:0] lane_eq = 0, lane_lt = 0;
    wire [3:0] mask;

    thread_mask_reg #(.N_LANES(4)) dut (.clk(clk), .rst(rst), .mask_en(mask_en),
        .mask_fn(mask_fn), .lane_eq(lane_eq), .lane_lt(lane_lt), .mask(mask));

    always #5 clk = ~clk;

    integer errors = 0, checks = 0;
    task check(input [8*40-1:0] what, input [3:0] exp_v);
        begin
            checks = checks + 1;
            if (mask !== exp_v) begin
                errors = errors + 1;
                $display("  FAIL %0s: mask = %b, expected %b", what, mask, exp_v);
            end
        end
    endtask

    // Apply one mask instruction for one clock cycle, then look at the result.
    task apply(input en, input [1:0] fn, input [3:0] eq, input [3:0] lt);
        begin
            @(negedge clk);
            mask_en = en; mask_fn = fn; lane_eq = eq; lane_lt = lt;
            @(posedge clk); #1;
            mask_en = 0;
        end
    endtask

    initial begin
        $dumpfile("sim/thread_mask_reg_tb.vcd");
        $dumpvars(0, thread_mask_reg_tb);
        #12;
        check("reset makes every lane active", 4'b1111);
        rst = 0;

        apply(1, 2'd1, 4'b0101, 4'b1010);  check("MEQ loads the eq results", 4'b0101);
        apply(1, 2'd2, 4'b0101, 4'b1010);  check("MLT loads the lt results", 4'b1010);
        apply(1, 2'd3, 4'b0000, 4'b0000);  check("MINV flips the mask", 4'b0101);
        apply(1, 2'd3, 4'b1111, 4'b1111);  check("MINV twice restores it", 4'b1010);
        apply(0, 2'd1, 4'b1111, 4'b1111);  check("mask_en = 0 holds the mask", 4'b1010);
        apply(0, 2'd0, 4'b0000, 4'b0000);  check("mask_en = 0 holds (MALL code)", 4'b1010);
        apply(1, 2'd1, 4'b0000, 4'b1111);  check("MEQ can switch every lane off", 4'b0000);
        apply(1, 2'd0, 4'b0000, 4'b0000);  check("MALL switches every lane on", 4'b1111);
        apply(1, 2'd2, 4'b1111, 4'b0000);  check("MLT replaces, does not AND", 4'b0000);
        apply(1, 2'd2, 4'b0000, 4'b0110);  check("an inactive lane can come back", 4'b0110);

        @(negedge clk); rst = 1; #2;
        check("reset again", 4'b1111);

        if (errors == 0) $display("thread_mask_reg_tb: PASS (%0d checks)", checks);
        else             $display("thread_mask_reg_tb: FAIL (%0d of %0d checks failed)", errors, checks);
        $finish;
    end
endmodule