// =====================================================================
// thread_mask_reg.v — Per-lane "active" bits (the lane mask)
// Segment 4: GPU execution model
//
// One flip-flop per lane. mask[i] = 1 means lane i is ACTIVE.
// An inactive lane still receives every instruction, but the dispatch
// unit suppresses its register writes and its memory requests, so the
// instruction has no effect on that lane.
//
// The mask is changed only by the four mask instructions (opcode E).
// The 2-bit function code comes from the instruction's rd field:
//   0  MALL          every lane active again
//   1  MEQ Rs1, Rs2  lane active where R[rs1] == R[rs2]
//   2  MLT Rs1, Rs2  lane active where R[rs1] <  R[rs2]   (unsigned)
//   3  MINV          flip every bit (turns a "then" mask into the "else" mask)
//
// MEQ and MLT REPLACE the mask. They are evaluated in every lane, active
// or not, because each lane's comparison uses that lane's own registers.
// Replacing (rather than AND-ing) means conditions cannot be nested.
// Nesting needs a stack of saved masks, which is the step from SIMD
// with masking to full SIMT, and is future work.
// =====================================================================
module thread_mask_reg #(
    parameter N_LANES = 4
) (
    input                     clk,
    input                     rst,
    input                     mask_en,   // a mask instruction executes this cycle
    input      [1:0]          mask_fn,   // which one (see table above)
    input      [N_LANES-1:0]  lane_eq,   // per lane: R[rs1] == R[rs2]
    input      [N_LANES-1:0]  lane_lt,   // per lane: R[rs1] <  R[rs2]
    output reg [N_LANES-1:0]  mask
);

    localparam FN_ALL = 2'd0, FN_EQ = 2'd1, FN_LT = 2'd2, FN_INV = 2'd3;

    always @(posedge clk or posedge rst) begin
        if (rst)
            mask <= {N_LANES{1'b1}};             // after reset every lane is active
        else if (mask_en) begin
            case (mask_fn)
                FN_ALL: mask <= {N_LANES{1'b1}};
                FN_EQ : mask <= lane_eq;
                FN_LT : mask <= lane_lt;
                FN_INV: mask <= ~mask;
            endcase
        end
    end

endmodule