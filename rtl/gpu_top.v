// =====================================================================
// gpu_top.v — Segment 4 top level: the GPU execution model
//
//   host --> [ queue 0 FIFO ] --+
//                               +--> scheduler --> controller FSM --> PE array
//   host --> [ queue 1 FIFO ] --+     (who is next)  (start / wait)   (lanes, mask,
//                                                                      shared memory)
//
// A command is one byte: the low PC_WIDTH bits are the start address of
// a kernel in the instruction ROM. The ROM holds several kernels, each
// ending in HALT. The host pushes commands and does not wait; the
// controller runs them one at a time.
//
// `cmd_dropped` is a sticky error bit: it goes high if the host ever
// pushed into a full queue, and stays high until reset.
// =====================================================================
module gpu_top #(
    parameter N_LANES    = 4,
    parameter DATA_WIDTH = 8,
    parameter PC_WIDTH   = 6,                 // 64 instructions: room for several kernels
    parameter CMD_WIDTH  = 8,
    parameter FIFO_ADDR_W = 3,                // 8 commands per queue
    parameter PROG_FILE  = "program.hex",
    parameter DATA_FILE  = ""
) (
    input                    clk,
    input                    rst,

    // ---- host side: two command queues ----
    input                    q0_wr_en,
    input  [CMD_WIDTH-1:0]   q0_wr_data,
    output                   q0_full,
    input                    q1_wr_en,
    input  [CMD_WIDTH-1:0]   q1_wr_data,
    output                   q1_full,

    // ---- status ----
    output                   busy,          // a command is being handled
    output                   idle,          // nothing running and nothing queued
    output                   done,          // one-cycle pulse per finished kernel
    output [15:0]            cmd_count,     // kernels completed
    output reg               cmd_dropped,   // sticky: a push hit a full queue

    // ---- debug taps ----
    output                   cmd_start_dbg, // pulse: a kernel starts this cycle
    output [PC_WIDTH-1:0]    cmd_addr_dbg,  // its start address
    output                   cmd_src_dbg,   // queue it came from (valid with cmd_take)
    output                   cmd_take_dbg,
    output [2:0]             ctrl_state_dbg,
    output [PC_WIDTH-1:0]    pc_dbg,
    output [11:0]            instr_dbg,
    output [N_LANES-1:0]     mask_dbg,
    output [N_LANES-1:0]     lane_we_dbg,
    output                   array_halted_dbg,
    output [15:0]            cycle_cnt,     // array counters, summed over all kernels
    output [15:0]            instr_cnt,
    output [15:0]            load_cnt,
    output [15:0]            conflict_cnt
);

    // ---------------- the two command queues ----------------
    wire                 q0_empty, q1_empty, q0_pop, q1_pop, q0_ovf, q1_ovf;
    wire [CMD_WIDTH-1:0] q0_head, q1_head;

    command_fifo #(.WIDTH(CMD_WIDTH), .ADDR_W(FIFO_ADDR_W)) u_q0 (
        .clk(clk), .rst(rst),
        .wr_en(q0_wr_en), .wr_data(q0_wr_data), .full(q0_full), .overflow(q0_ovf),
        .rd_en(q0_pop), .rd_data(q0_head), .empty(q0_empty), .underflow(), .count());

    command_fifo #(.WIDTH(CMD_WIDTH), .ADDR_W(FIFO_ADDR_W)) u_q1 (
        .clk(clk), .rst(rst),
        .wr_en(q1_wr_en), .wr_data(q1_wr_data), .full(q1_full), .overflow(q1_ovf),
        .rd_en(q1_pop), .rd_data(q1_head), .empty(q1_empty), .underflow(), .count());

    // ---------------- scheduler ----------------
    wire                 cmd_valid, cmd_take, cmd_src;
    wire [CMD_WIDTH-1:0] cmd_data;

    scheduler #(.WIDTH(CMD_WIDTH)) u_sched (
        .clk(clk), .rst(rst),
        .q0_empty(q0_empty), .q0_data(q0_head), .q0_pop(q0_pop),
        .q1_empty(q1_empty), .q1_data(q1_head), .q1_pop(q1_pop),
        .cmd_valid(cmd_valid), .cmd_data(cmd_data), .cmd_src(cmd_src),
        .cmd_take(cmd_take), .last_dbg());

    // ---------------- controller ----------------
    wire                start, array_halted;
    wire [PC_WIDTH-1:0] start_addr;

    gpu_controller_fsm #(.ADDR_W(PC_WIDTH)) u_ctrl (
        .clk(clk), .rst(rst),
        .cmd_valid(cmd_valid), .cmd_addr(cmd_data[PC_WIDTH-1:0]), .cmd_take(cmd_take),
        .start(start), .start_addr(start_addr), .array_halted(array_halted),
        .busy(busy), .done(done), .cmd_count(cmd_count), .state_dbg(ctrl_state_dbg));

    // ---------------- the PE array, in controller mode ----------------
    pe_array #(
        .N_LANES(N_LANES), .DATA_WIDTH(DATA_WIDTH), .PC_WIDTH(PC_WIDTH),
        .START_HALTED(1), .PROG_FILE(PROG_FILE), .DATA_FILE(DATA_FILE)
    ) u_array (
        .clk(clk), .rst(rst), .start(start), .start_addr(start_addr), .halted(array_halted),
        .cycle_cnt(cycle_cnt), .instr_cnt(instr_cnt), .load_cnt(load_cnt), .conflict_cnt(conflict_cnt),
        .pc_dbg(pc_dbg), .instr_dbg(instr_dbg), .regs_dbg(), .alu_dbg(),
        .lane_we_dbg(lane_we_dbg), .mem_req_dbg(), .mem_grant_dbg(), .mask_dbg(mask_dbg));

    // ---------------- status ----------------
    assign idle = ~busy & ~cmd_valid;

    always @(posedge clk or posedge rst) begin
        if (rst)                  cmd_dropped <= 1'b0;
        else if (q0_ovf | q1_ovf) cmd_dropped <= 1'b1;
    end

    assign cmd_start_dbg    = start;
    assign cmd_addr_dbg     = start_addr;
    assign cmd_src_dbg      = cmd_src;
    assign cmd_take_dbg     = cmd_take;
    assign array_halted_dbg = array_halted;

endmodule