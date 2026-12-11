// =====================================================================
// pe_lane.v — One Processing Element (PE) lane
// Segment 3: SIMD PE array
//
// A lane is the "back end" of the Segment 1 CPU and nothing else:
//   * its OWN register file (R0..R3)      -> rtl/register_file.v, reused
//   * its OWN ALU                         -> rtl/alu.v, reused
//   * two small muxes (ALU operand B, and what gets written back)
//
// A lane has NO program counter, NO instruction memory and NO decoder.
// Every control input below is BROADCAST: the dispatch unit drives the
// same value into all N lanes. Only three things differ between lanes:
//   1. LANE_ID   (a constant, different for each instance)
//   2. reg_we    (so loads can finish at different times on a bank conflict)
//   3. mem_rdata (each lane gets its own word back from shared memory)
//
// Memory instructions reuse the ALU as the address adder:
//   address = R[ra] + imm     comes out on alu_result
//   store data = R[rb]        comes out on store_data
//
// Segment 4: the lane also reports two comparison results for the mask
// instructions. It does not know whether it is active; masking is done
// outside the lane, by gating reg_we and the memory request.
//   alu_zero = 1 when R[ra] == R[rb]   (the ALU runs CMP, i.e. a - b)
//   cmp_lt   = 1 when R[ra] <  R[rb]   (unsigned, a separate comparator)
// =====================================================================
module pe_lane #(
    parameter DATA_WIDTH = 8,
    parameter LANE_ID    = 0
) (
    input                     clk,
    input                     rst,

    // ---- Broadcast from dispatch_unit (identical in every lane) ----
    input      [1:0]            rd_addr,    // register to write
    input      [1:0]            ra_addr,    // register read on port 1 (ALU operand A)
    input      [1:0]            rb_addr,    // register read on port 2 (ALU operand B / store data)
    input      [3:0]            imm,        // 4-bit immediate, zero-extended here
    input      [3:0]            alu_op,     // same encoding as rtl/alu.v
    input      [1:0]            b_sel,      // ALU operand B: 0 = register, 1 = immediate, 2 = lane ID
    input                       wb_sel,     // write-back data: 0 = ALU result, 1 = memory read data

    // ---- Per-lane ----
    input                       reg_we,     // write R[rd] at the next clock edge
    input      [DATA_WIDTH-1:0] mem_rdata,  // word returned by shared memory for THIS lane
    output     [DATA_WIDTH-1:0] alu_result, // also the memory address for LD/ST
    output     [DATA_WIDTH-1:0] store_data, // data for ST
    output                      alu_zero,   // with alu_op = CMP: R[ra] == R[rb]
    output                      cmp_lt,     // R[ra] < R[rb], unsigned

    // ---- Debug tap: {R3, R2, R1, R0} ----
    output     [4*DATA_WIDTH-1:0] regs_dbg
);

    localparam B_REG = 2'd0, B_IMM = 2'd1, B_LANE = 2'd2;

    wire [DATA_WIDTH-1:0] rdata_a, rdata_b;

    // The one constant that makes this lane different from its neighbours.
    wire [DATA_WIDTH-1:0] lane_id = LANE_ID;

    wire [DATA_WIDTH-1:0] imm_ext = {{(DATA_WIDTH-4){1'b0}}, imm};

    wire [DATA_WIDTH-1:0] alu_b = (b_sel == B_IMM)  ? imm_ext :
                                  (b_sel == B_LANE) ? lane_id :
                                                      rdata_b;

    wire [DATA_WIDTH-1:0] wb_data = wb_sel ? mem_rdata : alu_result;

    register_file #(.WIDTH(DATA_WIDTH), .ADDR(2)) u_regs (
        .clk    (clk),
        .rst    (rst),
        .we     (reg_we),
        .waddr  (rd_addr),
        .wdata  (wb_data),
        .raddr1 (ra_addr),
        .raddr2 (rb_addr),
        .rdata1 (rdata_a),
        .rdata2 (rdata_b)
    );

    alu #(.WIDTH(DATA_WIDTH)) u_alu (
        .a      (rdata_a),
        .b      (alu_b),
        .op     (alu_op),
        .result (alu_result),
        .zero   (alu_zero)
    );

    assign store_data = rdata_b;

    // The 8-bit ALU has no carry output, so "less than" gets its own comparator.
    assign cmp_lt = (rdata_a < rdata_b);

    assign regs_dbg = {u_regs.regs[3], u_regs.regs[2], u_regs.regs[1], u_regs.regs[0]};

endmodule