// =====================================================================
// pe_lane_tb.v — Unit test for one PE lane
//
// Two lanes (ID 0 and ID 3) are driven by the SAME broadcast signals,
// exactly as the dispatch unit will drive them. The test shows that
// they behave identically except where the lane ID or their own memory
// data is involved.
// =====================================================================
`timescale 1ns/1ps
module pe_lane_tb;
    reg        clk = 0, rst = 1;
    reg  [1:0] rd_addr = 0, ra_addr = 0, rb_addr = 0, b_sel = 0;
    reg  [3:0] imm = 0, alu_op = 0;
    reg        wb_sel = 0, we = 0;
    reg  [7:0] rdata_a = 0, rdata_b = 0;          // per-lane memory data
    wire [7:0] alu_a, alu_b, st_a, st_b;
    wire [31:0] regs_a, regs_b;

    pe_lane #(.LANE_ID(0)) lane_a (.clk(clk), .rst(rst), .rd_addr(rd_addr), .ra_addr(ra_addr),
        .rb_addr(rb_addr), .imm(imm), .alu_op(alu_op), .b_sel(b_sel), .wb_sel(wb_sel),
        .reg_we(we), .mem_rdata(rdata_a), .alu_result(alu_a), .store_data(st_a),
        .alu_zero(), .regs_dbg(regs_a));
    pe_lane #(.LANE_ID(3)) lane_b (.clk(clk), .rst(rst), .rd_addr(rd_addr), .ra_addr(ra_addr),
        .rb_addr(rb_addr), .imm(imm), .alu_op(alu_op), .b_sel(b_sel), .wb_sel(wb_sel),
        .reg_we(we), .mem_rdata(rdata_b), .alu_result(alu_b), .store_data(st_b),
        .alu_zero(), .regs_dbg(regs_b));

    always #5 clk = ~clk;

    integer errors = 0, checks = 0;
    task check8(input [8*28-1:0] what, input [7:0] got, input [7:0] exp_v);
        begin
            checks = checks + 1;
            if (got !== exp_v) begin
                errors = errors + 1;
                $display("  FAIL %0s: got %0d expected %0d", what, got, exp_v);
            end
        end
    endtask

    // Drive one "instruction" for one clock cycle.
    task drive(input [3:0] op, input [1:0] rd, input [1:0] ra, input [1:0] rb,
               input [3:0] im, input [1:0] bs, input wb, input wr);
        begin
            @(negedge clk);
            alu_op = op; rd_addr = rd; ra_addr = ra; rb_addr = rb;
            imm = im; b_sel = bs; wb_sel = wb; we = wr;
        end
    endtask

    initial begin
        $dumpfile("sim/pe_lane_tb.vcd");
        $dumpvars(0, pe_lane_tb);
        #12 rst = 0;
        $display("--- pe_lane_tb ---");

        // 1. LID R0: operand B = lane ID, ALU passes it through
        drive(4'hA, 2'd0, 0, 0, 0, 2'd2, 0, 1); #1;
        check8("LID alu, lane 0", alu_a, 0);
        check8("LID alu, lane 3", alu_b, 3);
        // 2. MOVI R1, 9: same constant in both lanes
        drive(4'hA, 2'd1, 0, 0, 4'd9, 2'd1, 0, 1); #1;
        check8("LID wrote R0, lane 0", regs_a[7:0], 0);
        check8("LID wrote R0, lane 3", regs_b[7:0], 3);
        // 3. ADD R2, R0, R1: same instruction, different data
        drive(4'h1, 2'd2, 2'd0, 2'd1, 0, 2'd0, 0, 1); #1;
        check8("MOVI wrote R1, lane 0", regs_a[15:8], 9);
        check8("MOVI wrote R1, lane 3", regs_b[15:8], 9);
        check8("ADD alu, lane 0", alu_a, 9);
        check8("ADD alu, lane 3", alu_b, 12);
        // 4. Address for LD/ST: R0 + 4, and store data = R[rb] = R2. No write.
        drive(4'h1, 2'd3, 2'd0, 2'd2, 4'd4, 2'd1, 0, 0); #1;
        check8("ADD wrote R2, lane 0", regs_a[23:16], 9);
        check8("ADD wrote R2, lane 3", regs_b[23:16], 12);
        check8("address, lane 0", alu_a, 4);
        check8("address, lane 3", alu_b, 7);
        check8("store data, lane 0", st_a, 9);
        check8("store data, lane 3", st_b, 12);
        // 5. LD R3: write memory data (wb_sel = 1), a different word per lane
        rdata_a = 8'hA5; rdata_b = 8'h5A;
        drive(4'h1, 2'd3, 2'd0, 2'd0, 4'd4, 2'd1, 1, 1); #1;
        check8("we=0 left R3 alone, lane 0", regs_a[31:24], 0);
        check8("we=0 left R3 alone, lane 3", regs_b[31:24], 0);
        drive(4'h0, 0, 0, 0, 0, 0, 0, 0); #1;
        check8("LD wrote R3, lane 0", regs_a[31:24], 8'hA5);
        check8("LD wrote R3, lane 3", regs_b[31:24], 8'h5A);
        // 6. Reset clears every register
        @(negedge clk); rst = 1; #2;
        check8("reset R3, lane 0", regs_a[31:24], 0);
        check8("reset R0, lane 3", regs_b[7:0], 0);

        if (errors == 0) $display("pe_lane_tb: PASS (%0d checks)", checks);
        else             $display("pe_lane_tb: FAIL (%0d of %0d checks failed)", errors, checks);
        $finish;
    end
endmodule