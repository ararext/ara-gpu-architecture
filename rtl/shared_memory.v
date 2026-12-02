// =============================================================================
// shared_memory.v  -  Banked shared memory with a per-bank arbiter
// Segment 3 (SIMD PE array)
//
// What it is
//   One small memory that ALL lanes can read and write. It is split into
//   NUM_BANKS independent banks so that several lanes can be served in the
//   SAME clock cycle, as long as they hit DIFFERENT banks.
//
// Address mapping (low-order interleaving)
//     addr = { index , bank }      bank  = addr[BANK_BITS-1:0]
//                                  index = addr[ADDR_W-1:BANK_BITS]
//   So consecutive addresses sit in consecutive banks:
//     addr 0 -> bank 0, addr 1 -> bank 1, addr 2 -> bank 2, addr 3 -> bank 3,
//     addr 4 -> bank 0 again, ...
//   A vector access A[i] (lane i reads base+i) therefore never conflicts.
//
// Arbitration (one access per bank per cycle)
//   For every bank, the LOWEST-numbered lane that is requesting it wins.
//   Losing lanes keep their request up and win in a later cycle.
//   Fixed priority is safe here because each lane makes exactly ONE request
//   per instruction and the instruction does not finish until every lane is
//   served, so no lane can be starved.
//
// Timing (synchronous read, like a real FPGA Block RAM)
//   cycle k   : req[i]=1 and grant[i]=1  (grant is combinational)
//   edge      : bank reads mem[index] into its output register
//               (a store writes mem[index] at this same edge)
//   cycle k+1 : rvalid[i]=1 and rdata for lane i is valid
//   The requester must capture rdata in cycle k+1 (the lane does this by
//   writing it into its register file at the next edge).
//
// Known limitation (honest viva point)
//   Several lanes reading the SAME address are treated as a conflict and
//   serialised. Real GPUs broadcast in that case. Left as future work.
// =============================================================================
module shared_memory #(
    parameter N_LANES   = 4,
    parameter BANK_BITS = 2,            // NUM_BANKS = 2**BANK_BITS
    parameter ADDR_W    = 8,            // 256 bytes total
    parameter DATA_W    = 8,
    parameter INIT_FILE = ""            // optional flat hex image, address order
)(
    input  wire                       clk,
    input  wire                       rst,          // async, active high
    // one request port per lane, packed into flat buses
    input  wire [N_LANES-1:0]         req,
    input  wire [N_LANES-1:0]         we,           // 1 = store, 0 = load
    input  wire [N_LANES*ADDR_W-1:0]  addr_flat,    // lane i = [i*ADDR_W +: ADDR_W]
    input  wire [N_LANES*DATA_W-1:0]  wdata_flat,   // lane i = [i*DATA_W +: DATA_W]
    output reg  [N_LANES-1:0]         grant,        // request accepted THIS cycle
    output reg  [N_LANES-1:0]         rvalid,       // load data valid THIS cycle
    output reg  [N_LANES*DATA_W-1:0]  rdata_flat
);
    localparam NUM_BANKS = 1 << BANK_BITS;
    localparam IDX_W     = ADDR_W - BANK_BITS;
    localparam DEPTH     = 1 << IDX_W;              // words per bank

    integer i, j;

    // ---------------------------------------------------------------------
    // 1. Which bank does each lane want?
    // ---------------------------------------------------------------------
    reg [N_LANES*BANK_BITS-1:0] lane_bank;
    always @* begin
        for (i = 0; i < N_LANES; i = i + 1)
            lane_bank[i*BANK_BITS +: BANK_BITS] = addr_flat[i*ADDR_W +: BANK_BITS];
    end

    // ---------------------------------------------------------------------
    // 2. Arbiter: lane i is granted unless a lower lane j wants the same bank
    // ---------------------------------------------------------------------
    always @* begin
        for (i = 0; i < N_LANES; i = i + 1) begin
            grant[i] = req[i];
            for (j = 0; j < i; j = j + 1)
                if (req[j] &&
                    lane_bank[j*BANK_BITS +: BANK_BITS] ==
                    lane_bank[i*BANK_BITS +: BANK_BITS])
                    grant[i] = 1'b0;
        end
    end

    // ---------------------------------------------------------------------
    // 3. Crossbar (lane -> bank): steer each winner's request to its bank.
    //    At most one lane is granted per bank, so there is never a collision.
    // ---------------------------------------------------------------------
    reg [NUM_BANKS-1:0]        bank_en, bank_we;
    reg [NUM_BANKS*IDX_W-1:0]  bank_idx;
    reg [NUM_BANKS*DATA_W-1:0] bank_wdata;
    reg [BANK_BITS-1:0]        b;
    always @* begin
        bank_en    = {NUM_BANKS{1'b0}};
        bank_we    = {NUM_BANKS{1'b0}};
        bank_idx   = {NUM_BANKS*IDX_W{1'b0}};
        bank_wdata = {NUM_BANKS*DATA_W{1'b0}};
        b          = {BANK_BITS{1'b0}};
        for (i = 0; i < N_LANES; i = i + 1) begin
            if (grant[i]) begin
                b = lane_bank[i*BANK_BITS +: BANK_BITS];
                bank_en[b]                    = 1'b1;
                bank_we[b]                    = we[i];
                bank_idx[b*IDX_W +: IDX_W]    = addr_flat[i*ADDR_W+BANK_BITS +: IDX_W];
                bank_wdata[b*DATA_W +: DATA_W] = wdata_flat[i*DATA_W +: DATA_W];
            end
        end
    end

    // ---------------------------------------------------------------------
    // 4. The banks: each is a plain single-port synchronous RAM
    //    (this coding style is what Vivado maps onto Block RAM later)
    // ---------------------------------------------------------------------
    wire [NUM_BANKS*DATA_W-1:0] bank_rdata;

    genvar g;
    generate
        for (g = 0; g < NUM_BANKS; g = g + 1) begin : g_bank
            reg [DATA_W-1:0] mem [0:DEPTH-1];
            reg [DATA_W-1:0] rdata_q;

            always @(posedge clk) begin
                if (bank_en[g]) begin
                    if (bank_we[g])
                        mem[bank_idx[g*IDX_W +: IDX_W]] <= bank_wdata[g*DATA_W +: DATA_W];
                    rdata_q <= mem[bank_idx[g*IDX_W +: IDX_W]];   // read-first
                end
            end
            assign bank_rdata[g*DATA_W +: DATA_W] = rdata_q;

            // Initial contents: zero, then optionally the flat image.
            // Flat address a lives in bank (a % NUM_BANKS) at index (a / NUM_BANKS).
            reg [DATA_W-1:0] image [0:NUM_BANKS*DEPTH-1];
            integer k;
            initial begin
                rdata_q = {DATA_W{1'b0}};
                for (k = 0; k < NUM_BANKS*DEPTH; k = k + 1) image[k] = {DATA_W{1'b0}};
                if (INIT_FILE != "") $readmemh(INIT_FILE, image);
                for (k = 0; k < DEPTH; k = k + 1) mem[k] = image[k*NUM_BANKS + g];
            end
        end
    endgenerate

    // ---------------------------------------------------------------------
    // 5. Return path (bank -> lane): remember who was granted which bank,
    //    then route that bank's output register back next cycle.
    // ---------------------------------------------------------------------
    reg [N_LANES-1:0]           grant_q, we_q;
    reg [N_LANES*BANK_BITS-1:0] lane_bank_q;
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            grant_q     <= {N_LANES{1'b0}};
            we_q        <= {N_LANES{1'b0}};
            lane_bank_q <= {N_LANES*BANK_BITS{1'b0}};
        end else begin
            grant_q     <= grant;
            we_q        <= we;
            lane_bank_q <= lane_bank;
        end
    end

    always @* begin
        for (i = 0; i < N_LANES; i = i + 1) begin
            rvalid[i] = grant_q[i] & ~we_q[i];
            rdata_flat[i*DATA_W +: DATA_W] =
                bank_rdata[lane_bank_q[i*BANK_BITS +: BANK_BITS]*DATA_W +: DATA_W];
        end
    end

endmodule