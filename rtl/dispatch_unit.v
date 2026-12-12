// =====================================================================
// dispatch_unit.v — Shared decode + sequencer for the PE array
// Segment 3: SIMD PE array
//
// This is the ONE place an instruction is decoded. Its outputs are
// broadcast to every lane, so all lanes execute the same instruction
// in the same cycle (lockstep SIMD).
//
// Decode
//   The Segment 1 control_unit is reused unchanged for opcodes 0..A, F.
//   A thin layer on top adds the three Segment 3 opcodes:
//     B  LID Rd            Rd = lane ID
//     C  LD  Rd, [Rs1+imm] Rd = mem[R[rs1] + imm]
//     D  ST  Rs, [Rb+imm]  mem[R[rb] + imm] = R[rs]   (the rd field holds Rs)
//
// Sequencer (how many cycles an instruction takes)
//   ALU / MOVI / LID / NOP : 1 cycle
//   ST                     : 1 cycle + 1 for every extra cycle of bank conflict
//   LD                     : 2 cycles (request, then data returns)
//                            + 1 for every extra cycle of bank conflict
//   HALT                   : 1 cycle, then the array stays halted
//
// Memory handshake (see rtl/shared_memory.v)
//   A lane keeps requesting until it is granted. `served` remembers the
//   lanes that were granted in an earlier cycle of the SAME instruction.
//   The instruction is finished when every lane has been served.
//
// Segment 4: lane masking (see rtl/thread_mask_reg.v)
//     E  MALL / MEQ Rs1,Rs2 / MLT Rs1,Rs2 / MINV   (function in the rd field)
//   The mask is applied HERE, in three places, and nowhere else:
//     1. lane_we    : an inactive lane never writes a register
//     2. mem_req    : an inactive lane never asks for memory
//     3. all_served : an inactive lane counts as already served, so the
//                     instruction does not wait for it
//
// Segment 4: start / stop under a controller (see rtl/gpu_controller_fsm.v)
//   START_HALTED = 0 : run from address 0 after reset (Segment 3 behaviour)
//   START_HALTED = 1 : wait in S_HALT after reset until `start` pulses
//   A `start` pulse while halted moves the sequencer back to S_RUN and
//   switches every lane on again (it acts as a built-in MALL), so one
//   kernel can never leave lanes switched off for the next one.
//   HALT therefore means "this kernel is finished", not "stop for ever".
// =====================================================================
module dispatch_unit #(
    parameter N_LANES      = 4,
    parameter START_HALTED = 0
) (
    input                     clk,
    input                     rst,
    input      [11:0]         instr,

    // ---- Broadcast to every lane ----
    output     [1:0]          rd_addr,
    output     [1:0]          ra_addr,
    output     [1:0]          rb_addr,
    output     [3:0]          imm,
    output     [3:0]          alu_op,
    output     [1:0]          b_sel,       // 0 = register, 1 = immediate, 2 = lane ID
    output                    wb_sel,      // 1 = write memory data (LD)

    // ---- Per-lane register write enables ----
    output     [N_LANES-1:0]  lane_we,

    // ---- Lane mask (Segment 4) ----
    input      [N_LANES-1:0]  lane_mask,   // 1 = lane is active
    output                    mask_en,     // a mask instruction executes this cycle
    output     [1:0]          mask_fn,     // 0 MALL, 1 MEQ, 2 MLT, 3 MINV

    // ---- Shared-memory handshake ----
    output     [N_LANES-1:0]  mem_req,
    output                    mem_we,      // 1 = store
    input      [N_LANES-1:0]  mem_grant,
    input      [N_LANES-1:0]  mem_rvalid,

    // ---- Sequencing / status ----
    input                     start,       // pulse: leave S_HALT and run again
    output                    pc_hold,     // freeze the shared PC this cycle
    output                    instr_done,  // the current instruction finishes this cycle
    output                    is_load,     // current instruction is LD
    output                    mem_wait,    // this cycle is lost to a bank conflict
    output                    halted,
    output     [1:0]          state_dbg
);

    localparam OP_ADD  = 4'h1;
    localparam OP_CMP  = 4'h9;
    localparam OP_MOVI = 4'hA;
    localparam OP_LID  = 4'hB;
    localparam OP_LD   = 4'hC;
    localparam OP_ST   = 4'hD;
    localparam OP_MASK = 4'hE;

    localparam S_RUN  = 2'd0;   // issue the instruction (and memory requests)
    localparam S_WAIT = 2'd1;   // LD only: last lanes' data comes back this cycle
    localparam S_HALT = 2'd2;

    // ---------------- instruction fields ----------------
    wire [3:0] opcode = instr[11:8];
    assign rd_addr = instr[7:6];
    assign ra_addr = instr[5:4];
    assign imm     = instr[3:0];

    // ---------------- Segment 1 decoder, reused ----------------
    wire       base_reg_write, base_use_imm, base_halt;
    wire [3:0] base_alu_op;

    control_unit u_ctrl (
        .opcode    (opcode),
        .reg_write (base_reg_write),
        .alu_op    (base_alu_op),
        .use_imm   (base_use_imm),
        .halt      (base_halt),
        .uses_rs1  (),
        .uses_rs2  ()
    );

    // ---------------- Segment 3 additions ----------------
    wire is_lid = (opcode == OP_LID);
    wire is_ld  = (opcode == OP_LD);
    wire is_st  = (opcode == OP_ST);
    wire is_mem  = is_ld | is_st;
    wire is_mask = (opcode == OP_MASK);

    // LD/ST use the ALU as "base + offset"; LID passes the lane ID through
    // the ALU exactly the way MOVI passes an immediate through.
    // A mask instruction runs CMP (a - b) so each lane's zero flag says
    // whether its two registers are equal.
    assign alu_op = is_mem  ? OP_ADD  :
                    is_lid  ? OP_MOVI :
                    is_mask ? OP_CMP  :
                              base_alu_op;

    assign b_sel  = is_lid                  ? 2'd2 :
                    (is_mem | base_use_imm) ? 2'd1 :
                                              2'd0;

    // ST has two register operands and no destination, so the rd field
    // carries the DATA register and is read on port 2.
    assign rb_addr = is_st ? instr[7:6] : instr[1:0];

    assign wb_sel  = is_ld;
    assign mem_we  = is_st;
    assign is_load = is_ld;

    // ---------------- sequencer ----------------
    reg  [1:0]         state;
    reg  [N_LANES-1:0] served;

    wire run        = (state == S_RUN) & ~rst;          // no memory traffic during reset
    // An inactive lane is treated as already served: nobody waits for it.
    wire all_served = &(served | mem_grant | ~lane_mask);

    // Only active lanes that have not been served yet ask for memory.
    assign mem_req  = (run & is_mem) ? (~served & lane_mask) : {N_LANES{1'b0}};
    assign mem_wait = run & is_mem & ~all_served;

    // When does each lane write its register file?
    //   LD            : in the cycle ITS data comes back (per lane)
    //   ALU/MOVI/LID  : all lanes together, in the single RUN cycle
    //   inactive lane : never
    assign lane_we  = (is_ld ? mem_rvalid
                             : {N_LANES{run & (base_reg_write | is_lid)}}) & lane_mask;

    // Mask instructions take one cycle and are never masked themselves:
    // an inactive lane must be able to become active again.
    // Starting a new kernel also forces the mask back to "all active".
    wire   restart  = start & (state == S_HALT);
    assign mask_en  = (run & is_mask) | restart;
    assign mask_fn  = restart ? 2'd0 : instr[7:6];

    assign instr_done = (run & ~is_mem & ~base_halt)   // 1-cycle instructions
                      | (run & is_st & all_served)     // store: last lane granted
                      | (state == S_WAIT);             // load: last data returned
    assign pc_hold    = ~instr_done;
    assign halted     = (state == S_HALT);
    assign state_dbg  = state;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state  <= START_HALTED ? S_HALT : S_RUN;
            served <= {N_LANES{1'b0}};
        end else begin
            case (state)
                S_RUN: begin
                    if (base_halt)
                        state <= S_HALT;
                    else if (is_mem) begin
                        if (all_served) begin
                            served <= {N_LANES{1'b0}};
                            if (is_ld) state <= S_WAIT;
                        end else
                            served <= served | mem_grant;
                    end
                end
                S_WAIT:  state <= S_RUN;
                default: state <= restart ? S_RUN : S_HALT;   // S_HALT: wait for start
            endcase
        end
    end

endmodule