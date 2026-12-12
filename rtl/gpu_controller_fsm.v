// =====================================================================
// gpu_controller_fsm.v — Command-level controller for the PE array
// Segment 4: GPU execution model
//
// Runs one command (= one kernel) at a time:
//
//        +--------------------------------------------------+
//        v                                                  |
//      IDLE --cmd_valid--> FETCH --> LOAD --> RUN --halted--> DONE
//        ^                   |
//        +--- no command ----+
//
//   IDLE  : nothing to do. Wait until the scheduler offers a command.
//   FETCH : take the command (pop its FIFO) and remember its address.
//   LOAD  : pulse `start` for one cycle. The shared PC jumps to the
//           kernel's first instruction and every lane is switched on.
//   RUN   : the array executes the kernel. Wait for HALT.
//   DONE  : one cycle to report completion and count the kernel.
//
// Two levels of control, on purpose:
//   this FSM          works per COMMAND  (which kernel, when to start)
//   dispatch_unit.v   works per INSTRUCTION (decode, memory, write-back)
// The fetch / decode / execute / memory / write-back steps of each
// instruction all happen inside RUN, under the dispatch unit.
//
// Cost: besides the kernel itself, every command keeps the controller
// busy for 4 cycles: FETCH, LOAD, one cycle in RUN to notice that the
// array has halted, and DONE. Back-to-back commands also pass through
// IDLE for one cycle. The system testbench measures this overhead.
//
// FSM hygiene: every state has an explicit next state, there is a
// default branch, and the outputs are decoded from the current state
// (cmd_take additionally checks that a command is really there).
// =====================================================================
module gpu_controller_fsm #(
    parameter ADDR_W = 6                 // width of a kernel start address
) (
    input                    clk,
    input                    rst,

    // ---- from / to the scheduler ----
    input                    cmd_valid,    // a command is waiting
    input      [ADDR_W-1:0]  cmd_addr,     // its kernel start address
    output                   cmd_take,     // pop it (one cycle, in FETCH)

    // ---- to / from the PE array ----
    output                   start,        // one-cycle pulse (in LOAD)
    output     [ADDR_W-1:0]  start_addr,
    input                    array_halted, // array is idle / kernel finished

    // ---- status ----
    output                   busy,         // not in IDLE
    output                   done,         // one-cycle pulse (in DONE)
    output reg [15:0]        cmd_count,    // kernels completed since reset
    output     [2:0]         state_dbg
);

    localparam S_IDLE  = 3'd0,
               S_FETCH = 3'd1,
               S_LOAD  = 3'd2,
               S_RUN   = 3'd3,
               S_DONE  = 3'd4;

    reg [2:0]        state;
    reg [ADDR_W-1:0] addr_q;               // start address of the current kernel

    // Outputs are a function of the state only (Moore style), except
    // cmd_take, which also checks that the command is really there.
    assign cmd_take   = (state == S_FETCH) & cmd_valid;
    assign start      = (state == S_LOAD);
    assign start_addr = addr_q;
    assign busy       = (state != S_IDLE);
    assign done       = (state == S_DONE);
    assign state_dbg  = state;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state     <= S_IDLE;
            addr_q    <= {ADDR_W{1'b0}};
            cmd_count <= 16'd0;
        end else begin
            case (state)
                S_IDLE:
                    if (cmd_valid) state <= S_FETCH;

                S_FETCH:
                    if (cmd_valid) begin
                        addr_q <= cmd_addr;        // remember it: the FIFO moves on
                        state  <= S_LOAD;
                    end else
                        state  <= S_IDLE;          // the command vanished: do not start

                S_LOAD:
                    state <= S_RUN;

                S_RUN:
                    if (array_halted) state <= S_DONE;

                S_DONE: begin
                    cmd_count <= cmd_count + 16'd1;
                    state     <= S_IDLE;
                end

                default:
                    state <= S_IDLE;               // unused encodings 5..7 recover to IDLE
            endcase
        end
    end

endmodule