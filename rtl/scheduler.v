// =====================================================================
// scheduler.v — Round-robin choice between two command queues
// Segment 4: GPU execution model
//
// The PE array can run one kernel at a time, but commands arrive in two
// queues (think of two clients: queue 0 for compute work, queue 1 for
// the graphics work of Segment 5). The scheduler decides whose command
// goes next and presents it to the controller as ONE stream.
//
// Policy: round-robin
//   only one queue has work : serve that queue
//   both have work          : serve the one that was NOT served last time
//   `last` remembers who was served last. It is reset to 1 so that
//   queue 0 goes first after reset.
//   Result: neither queue can starve the other, however full it is.
//
// The scheduler is almost entirely combinational. Its only state is the
// 1-bit `last`. It never stores a command: the chosen command stays in
// its FIFO (show-ahead read) until the controller takes it, and the pop
// goes to that same FIFO in the same cycle.
// =====================================================================
module scheduler #(
    parameter WIDTH = 8
) (
    input                    clk,
    input                    rst,

    // ---- the two queues (read sides of two command_fifo instances) ----
    input                    q0_empty,
    input      [WIDTH-1:0]   q0_data,
    output                   q0_pop,
    input                    q1_empty,
    input      [WIDTH-1:0]   q1_data,
    output                   q1_pop,

    // ---- one stream to the controller ----
    output                   cmd_valid,   // some queue has a command
    output     [WIDTH-1:0]   cmd_data,    // the command that would go next
    output                   cmd_src,     // which queue it comes from
    input                    cmd_take,    // controller takes it this cycle

    output                   last_dbg
);

    reg last;                              // queue served most recently

    wire both = ~q0_empty & ~q1_empty;

    // Who goes next?
    assign cmd_src   = both ? ~last : q0_empty;    // q0_empty = 1 means "only queue 1"
    assign cmd_valid = ~q0_empty | ~q1_empty;
    assign cmd_data  = cmd_src ? q1_data : q0_data;

    // Pop the queue we are serving, and only when there really is a command.
    wire take   = cmd_take & cmd_valid;
    assign q0_pop = take & ~cmd_src;
    assign q1_pop = take &  cmd_src;

    always @(posedge clk or posedge rst) begin
        if (rst)       last <= 1'b1;       // so that queue 0 is first
        else if (take) last <= cmd_src;
    end

    assign last_dbg = last;

endmodule