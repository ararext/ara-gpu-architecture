// =============================================================================
// shared_memory_tb.v  -  Self-checking test for the banked shared memory
//
// The task mem_op() behaves like the future dispatch unit:
//   * every active lane raises req with its address,
//   * a lane drops its request once it has been granted ("served"),
//   * the operation is finished when every active lane has been served.
// It counts how many cycles that took, so bank conflicts become a number.
//
// Init image (tb/smem_test.hex): mem[a] = 0x10 + a  for a = 0..15, rest 0.
// =============================================================================
`timescale 1ns/1ps
module shared_memory_tb;
    localparam N = 4;

    reg            clk = 0, rst = 1;
    reg  [N-1:0]   req = 0, we = 0;
    reg  [N*8-1:0] addr_flat = 0, wdata_flat = 0;
    wire [N-1:0]   grant, rvalid;
    wire [N*8-1:0] rdata_flat;

    shared_memory #(.N_LANES(N), .BANK_BITS(2), .ADDR_W(8), .DATA_W(8),
                    .INIT_FILE("tb/smem_test.hex")) dut (
        .clk(clk), .rst(rst), .req(req), .we(we),
        .addr_flat(addr_flat), .wdata_flat(wdata_flat),
        .grant(grant), .rvalid(rvalid), .rdata_flat(rdata_flat));

    always #5 clk = ~clk;

    integer errors = 0;
    integer checks = 0;

    // ---- peek: read a memory word directly (testbench-only backdoor) ----
    function [7:0] peek(input [7:0] a);
        case (a[1:0])
            2'd0: peek = dut.g_bank[0].mem[a[7:2]];
            2'd1: peek = dut.g_bank[1].mem[a[7:2]];
            2'd2: peek = dut.g_bank[2].mem[a[7:2]];
            2'd3: peek = dut.g_bank[3].mem[a[7:2]];
        endcase
    endfunction

    task check8(input [8*24-1:0] what, input [7:0] got, input [7:0] exp_v);
        begin
            checks = checks + 1;
            if (got !== exp_v) begin
                errors = errors + 1;
                $display("  FAIL %0s: got %02h expected %02h", what, got, exp_v);
            end
        end
    endtask

    // ---- one SIMD memory instruction across all active lanes ----
    reg [N*8-1:0] result;     // load data captured per lane
    integer       cycles;     // issue cycles the access took
    reg [N-1:0]   grant_log [0:7];

    task mem_op(input is_store, input [N-1:0] active,
                input [N*8-1:0] addrs, input [N*8-1:0] wdatas);
        reg [N-1:0] served;
        integer i;
        begin
            served = 0; cycles = 0; result = 0;
            while (served != active) begin
                @(negedge clk);
                addr_flat  = addrs;
                wdata_flat = wdatas;
                we         = {N{is_store}};
                req        = active & ~served;
                #1;
                if (cycles < 8) grant_log[cycles] = grant;
                served = served | grant;
                cycles = cycles + 1;
                @(posedge clk); #1;
                for (i = 0; i < N; i = i + 1)
                    if (rvalid[i]) result[i*8 +: 8] = rdata_flat[i*8 +: 8];
                if (cycles > 16) begin
                    $display("  FAIL: access never completed"); errors = errors + 1;
                    served = active;
                end
            end
            @(negedge clk); req = 0; we = 0;
        end
    endtask

    task show_grants(input [8*32-1:0] name);
        integer c;
        begin
            $write("  %-32s %0d cycle(s), grants per cycle:", name, cycles);
            for (c = 0; c < cycles && c < 8; c = c + 1) $write(" %b", grant_log[c]);
            $write("\n");
        end
    endtask

    task check_cycles(input integer exp_c);
        begin
            checks = checks + 1;
            if (cycles != exp_c) begin
                errors = errors + 1;
                $display("  FAIL: took %0d cycles, expected %0d", cycles, exp_c);
            end
        end
    endtask

    integer i;
    initial begin
        $dumpfile("sim/shared_memory.vcd");
        $dumpvars(0, shared_memory_tb);

        #12 rst = 0;
        $display("--- shared_memory_tb ---");

        // 1. initial image landed in the right banks
        for (i = 0; i < 16; i = i + 1) check8("init image", peek(i), 8'h10 + i);
        check8("init zero fill", peek(8'd200), 8'h00);

        // 2. conflict-free load: lanes read 0,1,2,3 -> banks 0,1,2,3
        mem_op(0, 4'b1111, {8'd3, 8'd2, 8'd1, 8'd0}, 0);
        show_grants("load stride 1 (0,1,2,3)");
        check_cycles(1);
        for (i = 0; i < N; i = i + 1) check8("stride-1 data", result[i*8 +: 8], 8'h10 + i);

        // 3. conflict-free load with an offset base: 5,6,7,8 -> banks 1,2,3,0
        mem_op(0, 4'b1111, {8'd8, 8'd7, 8'd6, 8'd5}, 0);
        show_grants("load stride 1 (5,6,7,8)");
        check_cycles(1);
        for (i = 0; i < N; i = i + 1) check8("offset data", result[i*8 +: 8], 8'h15 + i);

        // 4. two-way conflict: 0,4,1,5 -> banks 0,0,1,1
        mem_op(0, 4'b1111, {8'd5, 8'd1, 8'd4, 8'd0}, 0);
        show_grants("load 2-way conflict (0,4,1,5)");
        check_cycles(2);
        check8("2-way lane0", result[ 7: 0], 8'h10);
        check8("2-way lane1", result[15: 8], 8'h14);
        check8("2-way lane2", result[23:16], 8'h11);
        check8("2-way lane3", result[31:24], 8'h15);

        // 5. four-way conflict: stride 4 -> 0,4,8,12 all in bank 0
        mem_op(0, 4'b1111, {8'd12, 8'd8, 8'd4, 8'd0}, 0);
        show_grants("load 4-way conflict (stride 4)");
        check_cycles(4);
        for (i = 0; i < N; i = i + 1) check8("stride-4 data", result[i*8 +: 8], 8'h10 + 4*i);

        // 6. same address from every lane (no broadcast support -> serialised)
        mem_op(0, 4'b1111, {8'd2, 8'd2, 8'd2, 8'd2}, 0);
        show_grants("load same address x4");
        check_cycles(4);
        for (i = 0; i < N; i = i + 1) check8("same-addr data", result[i*8 +: 8], 8'h12);

        // 7. only some lanes request (lanes 1 and 3; addr 3 -> bank 3, addr 6 -> bank 2)
        mem_op(0, 4'b1010, {8'd6, 8'd0, 8'd3, 8'd0}, 0);
        show_grants("load lanes 1,3 only");
        check_cycles(1);
        check8("partial lane1", result[15: 8], 8'h13);
        check8("partial lane3", result[31:24], 8'h16);
        check8("partial lane0 untouched", result[7:0], 8'h00);

        // 8. conflict-free store to 32..35, then load it back
        mem_op(1, 4'b1111, {8'd35, 8'd34, 8'd33, 8'd32}, {8'hD3, 8'hC2, 8'hB1, 8'hA0});
        show_grants("store stride 1 (32..35)");
        check_cycles(1);
        check8("store 32", peek(32), 8'hA0);
        check8("store 33", peek(33), 8'hB1);
        check8("store 34", peek(34), 8'hC2);
        check8("store 35", peek(35), 8'hD3);

        // 9. conflicting store: 64,68,72,76 all bank 0
        mem_op(1, 4'b1111, {8'd76, 8'd72, 8'd68, 8'd64}, {8'h44, 8'h33, 8'h22, 8'h11});
        show_grants("store 4-way conflict");
        check_cycles(4);
        check8("store 64", peek(64), 8'h11);
        check8("store 68", peek(68), 8'h22);
        check8("store 72", peek(72), 8'h33);
        check8("store 76", peek(76), 8'h44);

        // 10. load the stored values back through the normal port
        mem_op(0, 4'b1111, {8'd35, 8'd34, 8'd33, 8'd32}, 0);
        check_cycles(1);
        check8("readback 32", result[ 7: 0], 8'hA0);
        check8("readback 35", result[31:24], 8'hD3);

        // 11. no request -> no grant, no rvalid
        @(negedge clk); req = 0; #1;
        checks = checks + 1;
        if (grant !== 0) begin errors = errors + 1; $display("  FAIL: grant without req"); end
        @(posedge clk); #1;
        checks = checks + 1;
        if (rvalid !== 0) begin errors = errors + 1; $display("  FAIL: rvalid without req"); end

        if (errors == 0) $display("shared_memory_tb: PASS (%0d checks)", checks);
        else             $display("shared_memory_tb: FAIL (%0d of %0d checks failed)", errors, checks);
        $finish;
    end
endmodule