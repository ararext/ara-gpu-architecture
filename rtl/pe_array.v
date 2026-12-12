// =====================================================================
// pe_array.v — Segment 3 top level: SIMD Processing Element array
//
//   ONE program counter  ─┐
//   ONE instruction ROM   ├─ shared front end (Segment 1 modules, reused)
//   ONE dispatch unit    ─┘
//           │  decoded instruction, broadcast
//           ▼
//   N pe_lane instances   — each with its own registers and ALU
//           │  per-lane address / data
//           ▼
//   shared_memory         — banked, one access per bank per cycle
//
//   thread_mask_reg       — Segment 4: one "active" bit per lane. The lanes
//                           report their comparison results, the mask
//                           register stores them, and the dispatch unit
//                           uses the mask to gate writes and memory requests.
//
// If each lane had its own PC and ROM this would be a multicore CPU.
// It is SIMD because there is exactly one instruction stream.
//
// Segment 4: with START_HALTED = 1 the array sits idle after reset. A
// one-cycle `start` pulse makes the shared PC jump to `start_addr` (this
// is the first use of the PC's jump port) and runs from there until HALT.
// Lane registers and shared memory are NOT cleared between kernels.
//
// Counters (same idea as Segment 2's cycles = retired + 3 + stalls):
//   cycle_cnt = instr_cnt + load_cnt + conflict_cnt
//     instr_cnt    : instructions executed, HALT included
//     load_cnt     : LD instructions (each needs one data-return cycle)
//     conflict_cnt : cycles lost because lanes collided on a memory bank
// =====================================================================
module pe_array #(
    parameter N_LANES    = 4,
    parameter DATA_WIDTH = 8,
    parameter PC_WIDTH   = 4,
    parameter BANK_BITS  = 2,                 // 4 memory banks
    parameter START_HALTED = 0,               // 1 = wait for `start` (controller mode)
    parameter PROG_FILE  = "program.hex",
    parameter DATA_FILE  = ""                 // initial shared-memory image
) (
    input                             clk,
    input                             rst,
    input                             start,        // pulse: run the kernel at start_addr
    input  [PC_WIDTH-1:0]             start_addr,
    output                            halted,       // idle: no kernel running

    output reg [15:0]                 cycle_cnt,
    output reg [15:0]                 instr_cnt,
    output reg [15:0]                 load_cnt,
    output reg [15:0]                 conflict_cnt,

    // ---- Debug taps (testbench / waveform) ----
    output [PC_WIDTH-1:0]             pc_dbg,
    output [11:0]                     instr_dbg,
    output [N_LANES*4*DATA_WIDTH-1:0] regs_dbg,     // lane i: [i*32 +: 32] = {R3,R2,R1,R0}
    output [N_LANES*DATA_WIDTH-1:0]   alu_dbg,      // lane i: [i*8 +: 8]
    output [N_LANES-1:0]              lane_we_dbg,
    output [N_LANES-1:0]              mem_req_dbg,
    output [N_LANES-1:0]              mem_grant_dbg,
    output [N_LANES-1:0]              mask_dbg      // 1 = lane active
);

    // ---------------- shared front end ----------------
    wire [PC_WIDTH-1:0] pc;
    wire [11:0]         instr;
    wire                pc_hold, instr_done, is_load, mem_wait;

    program_counter #(.WIDTH(PC_WIDTH)) u_pc (
        .clk       (clk),
        .rst       (rst),
        .hold      (pc_hold),
        .jump      (start & halted),          // only an idle array accepts a start
        .jump_addr (start_addr),
        .pc        (pc)
    );

    instruction_memory #(
        .ADDR_WIDTH  (PC_WIDTH),
        .INSTR_WIDTH (12),
        .FILE        (PROG_FILE)
    ) u_imem (
        .addr  (pc),
        .instr (instr)
    );

    // ---------------- broadcast bus ----------------
    wire [1:0]         rd_addr, ra_addr, rb_addr, b_sel;
    wire [3:0]         imm, alu_op;
    wire               wb_sel, mem_we;
    wire [N_LANES-1:0] lane_we, mem_req, mem_grant, mem_rvalid;

    // ---------------- lane mask (Segment 4) ----------------
    wire [N_LANES-1:0] lane_mask, lane_eq, lane_lt;
    wire               mask_en;
    wire [1:0]         mask_fn;

    thread_mask_reg #(.N_LANES(N_LANES)) u_mask (
        .clk     (clk),
        .rst     (rst),
        .mask_en (mask_en),
        .mask_fn (mask_fn),
        .lane_eq (lane_eq),
        .lane_lt (lane_lt),
        .mask    (lane_mask)
    );

    dispatch_unit #(.N_LANES(N_LANES), .START_HALTED(START_HALTED)) u_dispatch (
        .clk        (clk),
        .rst        (rst),
        .instr      (instr),
        .rd_addr    (rd_addr),
        .ra_addr    (ra_addr),
        .rb_addr    (rb_addr),
        .imm        (imm),
        .alu_op     (alu_op),
        .b_sel      (b_sel),
        .wb_sel     (wb_sel),
        .lane_we    (lane_we),
        .lane_mask  (lane_mask),
        .mask_en    (mask_en),
        .mask_fn    (mask_fn),
        .mem_req    (mem_req),
        .mem_we     (mem_we),
        .mem_grant  (mem_grant),
        .mem_rvalid (mem_rvalid),
        .start      (start),
        .pc_hold    (pc_hold),
        .instr_done (instr_done),
        .is_load    (is_load),
        .mem_wait   (mem_wait),
        .halted     (halted),
        .state_dbg  ()
    );

    // ---------------- the lanes ----------------
    wire [N_LANES*DATA_WIDTH-1:0] lane_addr, lane_wdata, lane_rdata;

    genvar g;
    generate
        for (g = 0; g < N_LANES; g = g + 1) begin : g_lane
            pe_lane #(.DATA_WIDTH(DATA_WIDTH), .LANE_ID(g)) u_lane (
                .clk        (clk),
                .rst        (rst),
                .rd_addr    (rd_addr),
                .ra_addr    (ra_addr),
                .rb_addr    (rb_addr),
                .imm        (imm),
                .alu_op     (alu_op),
                .b_sel      (b_sel),
                .wb_sel     (wb_sel),
                .reg_we     (lane_we[g]),
                .mem_rdata  (lane_rdata[g*DATA_WIDTH +: DATA_WIDTH]),
                .alu_result (lane_addr [g*DATA_WIDTH +: DATA_WIDTH]),
                .store_data (lane_wdata[g*DATA_WIDTH +: DATA_WIDTH]),
                .alu_zero   (lane_eq[g]),
                .cmp_lt     (lane_lt[g]),
                .regs_dbg   (regs_dbg[g*4*DATA_WIDTH +: 4*DATA_WIDTH])
            );
        end
    endgenerate

    // ---------------- shared memory ----------------
    shared_memory #(
        .N_LANES   (N_LANES),
        .BANK_BITS (BANK_BITS),
        .ADDR_W    (DATA_WIDTH),
        .DATA_W    (DATA_WIDTH),
        .INIT_FILE (DATA_FILE)
    ) u_mem (
        .clk        (clk),
        .rst        (rst),
        .req        (mem_req),
        .we         ({N_LANES{mem_we}}),
        .addr_flat  (lane_addr),
        .wdata_flat (lane_wdata),
        .grant      (mem_grant),
        .rvalid     (mem_rvalid),
        .rdata_flat (lane_rdata)
    );

    // ---------------- counters ----------------
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            cycle_cnt    <= 16'd0;
            instr_cnt    <= 16'd0;
            load_cnt     <= 16'd0;
            conflict_cnt <= 16'd0;
        end else if (!halted) begin
            cycle_cnt <= cycle_cnt + 16'd1;
            if (instr_done | (instr[11:8] == 4'hF)) instr_cnt    <= instr_cnt    + 16'd1;
            if (instr_done & is_load)               load_cnt     <= load_cnt     + 16'd1;
            if (mem_wait)                           conflict_cnt <= conflict_cnt + 16'd1;
        end
    end

    assign pc_dbg        = pc;
    assign instr_dbg     = instr;
    assign alu_dbg       = lane_addr;
    assign lane_we_dbg   = lane_we;
    assign mem_req_dbg   = mem_req;
    assign mem_grant_dbg = mem_grant;
    assign mask_dbg      = lane_mask;

endmodule