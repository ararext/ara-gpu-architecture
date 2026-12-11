// =====================================================================
// command_fifo.v — Synchronous FIFO for queued GPU commands
// Segment 4: GPU execution model
//
// First-in, first-out queue with one clock. A "host" pushes commands at
// the write side; the controller pops them at the read side when the PE
// array is free. The FIFO lets the two sides work at different times.
//
// Pointers
//   wptr : where the NEXT write goes        rptr : where the NEXT read comes from
//   Both are ONE BIT WIDER than the address (ADDR_W + 1 bits).
//   With 8 entries the address is 3 bits and the pointers are 4 bits.
//
//   Why the extra bit: with plain 3-bit pointers, "wptr == rptr" is true
//   both when the FIFO is empty and when it is full (the write pointer
//   has gone all the way round), so the two cases cannot be told apart.
//   The extra top bit counts how many times each pointer has wrapped:
//     empty : all bits equal                    (same position, same lap)
//     full  : low bits equal, top bit differs   (same position, one lap ahead)
//   The occupancy is simply wptr - rptr.
//
// Read style: "show-ahead" (first-word fall-through)
//   rd_data always shows the oldest entry without asking. rd_en means
//   "I have taken it, move on". The controller can look at the next
//   command first and pop it in the same cycle it starts work.
//
// Protection
//   A write while full is ignored and raises `overflow` for that cycle.
//   A read while empty is ignored and raises `underflow` for that cycle.
//   Exception: a write while full is ACCEPTED if a read happens in the
//   same cycle, because the read frees the slot at the same clock edge.
//
// FPGA note: the read is combinational, so this infers LUT RAM
// (distributed RAM), not block RAM. That is the normal choice for a
// small FIFO like this one.
// =====================================================================
module command_fifo #(
    parameter WIDTH  = 8,              // bits per command
    parameter ADDR_W = 3               // depth = 2**ADDR_W entries
) (
    input                    clk,
    input                    rst,       // async, active high

    // ---- write side ----
    input                    wr_en,
    input      [WIDTH-1:0]   wr_data,
    output                   full,
    output                   overflow,  // write attempted but dropped (this cycle)

    // ---- read side ----
    input                    rd_en,
    output     [WIDTH-1:0]   rd_data,   // oldest entry, valid whenever !empty
    output                   empty,
    output                   underflow, // read attempted on an empty FIFO (this cycle)

    output     [ADDR_W:0]    count      // entries currently stored: 0 .. DEPTH
);

    localparam DEPTH = 1 << ADDR_W;

    reg [WIDTH-1:0] mem [0:DEPTH-1];
    reg [ADDR_W:0]  wptr, rptr;        // one bit wider than the address

    assign empty = (wptr == rptr);
    assign full  = (wptr[ADDR_W] != rptr[ADDR_W]) &&
                   (wptr[ADDR_W-1:0] == rptr[ADDR_W-1:0]);
    assign count = wptr - rptr;

    // What actually happens this cycle
    wire do_read  = rd_en & ~empty;
    wire do_write = wr_en & (~full | do_read);   // full is fine if a slot frees now

    assign overflow  = wr_en & ~do_write;
    assign underflow = rd_en & empty;

    // Show-ahead read: the head of the queue is always visible.
    assign rd_data = mem[rptr[ADDR_W-1:0]];

    // The storage itself has no reset (it does not need one: an entry is
    // only ever read after it has been written).
    always @(posedge clk) begin
        if (do_write)
            mem[wptr[ADDR_W-1:0]] <= wr_data;
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            wptr <= {(ADDR_W+1){1'b0}};
            rptr <= {(ADDR_W+1){1'b0}};
        end else begin
            if (do_write) wptr <= wptr + 1'b1;
            if (do_read)  rptr <= rptr + 1'b1;
        end
    end

endmodule