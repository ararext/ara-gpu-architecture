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
// =====================================================================
module dispatch_unit #(
    parameter N_LANES = 4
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

    // ---- Shared-memory handshake ----
    output     [N_LANES-1:0]  mem_req,
    output                    mem_we,      // 1 = store
    input      [N_LANES-1:0]  mem_grant,
    input      [N_LANES-1:0]  mem_rvalid,

    // ---- Sequencing / status ----
    output                    pc_hold,     // freeze the shared PC this cycle
    output                    instr_done,  // the current instruction finishes this cycle
    output                    is_load,     // current instruction is LD
    output                    mem_wait,    // this cycle is lost to a bank conflict
    output                    halted,
    output     [1:0]          state_dbg
);

    localparam OP_ADD  = 4'h1;
    localparam OP_MOVI = 4'hA;
    localparam OP_LID  = 4'hB;
    localparam OP_LD   = 4'hC;
    localparam OP_ST   = 4'hD;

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
    wire is_mem = is_ld | is_st;

    // LD/ST use the ALU as "base + offset"; LID passes the lane ID through
    // the ALU exactly the way MOVI passes an immediate through.
    assign alu_op = is_mem ? OP_ADD  :
                    is_lid ? OP_MOVI :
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
    wire all_served = &(served | mem_grant);

    assign mem_req  = (run & is_mem) ? ~served : {N_LANES{1'b0}};
    assign mem_wait = run & is_mem & ~all_served;

    // When does each lane write its register file?
    //   LD            : in the cycle ITS data comes back (per lane)
    //   ALU/MOVI/LID  : all lanes together, in the single RUN cycle
    assign lane_we  = is_ld ? mem_rvalid
                            : {N_LANES{run & (base_reg_write | is_lid)}};

    assign instr_done = (run & ~is_mem & ~base_halt)   // 1-cycle instructions
                      | (run & is_st & all_served)     // store: last lane granted
                      | (state == S_WAIT);             // load: last data returned
    assign pc_hold    = ~instr_done;
    assign halted     = (state == S_HALT);
    assign state_dbg  = state;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state  <= S_RUN;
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
                default: state <= S_HALT;
            endcase
        end
    end

endmodule