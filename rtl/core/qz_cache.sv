// Direct-mapped cache: 64 lines x 64 bytes (4 KiB), write-through with a
// one-entry write buffer and no write-allocate. Hits take one cycle and
// requests can be issued back to back.
//
// CPU side (word addresses):
//   * cpu_req_valid is the request for this cycle; it is accepted when
//     cpu_advance is high (the pipeline moves). The SRAMs sample the address
//     at that clock edge.
//   * In the next cycle the tag is checked. On a hit, a load's data is on
//     cpu_resp_data in that same cycle; on a miss, cpu_busy rises and stays
//     high until the line has been fetched. cpu_resp_data then holds the
//     result until the next accepted load.
//   * Stores update the line on a hit and go to memory through the write
//     buffer. A store hit writes the data SRAM in its check cycle, so if
//     another request is waiting then (cpu_req_pending), the cache is busy
//     for one cycle. A store also waits while the write buffer is full.
//   * A read miss waits for the write buffer to drain, so memory always has
//     every older store.
//
// Storage (Sram22 macros, one-cycle synchronous read; enabled only when
// accessed):
//   u_meta       64 x 32: {valid, tag} per line
//   u_data[0:3]  4 banks of 256 x 32; word w of a line is in bank w % 4 at
//                row {index, w / 4}, so a 128-bit memory beat writes one row
//                of all four banks at once.
//
// Address (word address, 30 bits): tag [29:10] | index [9:4] | word [3:0]
module qz_cache
    import qz_pkg::*;
(
    input  logic                       clk,
    input  logic                       reset,

    input  logic                       cpu_req_valid,
    input  logic                       cpu_req_pending, // a request may be waiting (superset of valid)
    input  logic                       cpu_advance,     // the pipeline moves this cycle
    input  logic [29:0]                cpu_req_addr,
    input  logic [31:0]                cpu_req_data,
    input  logic [3:0]                 cpu_req_write,   // byte mask; 0 = read
    output logic                       cpu_busy,
    output logic [31:0]                cpu_resp_data,

    output logic                       mem_req_valid,
    input  logic                       mem_req_ready,
    output logic [MEM_ADDR_BITS-1:0]   mem_req_addr,
    output logic                       mem_req_rw,      // 1 = write
    output logic                       mem_req_data_valid,
    input  logic                       mem_req_data_ready,
    output logic [MEM_DATA_BITS-1:0]   mem_req_data_bits,
    output logic [MEM_DATA_BITS/8-1:0] mem_req_data_mask,
    input  logic                       mem_resp_valid,
    input  logic [MEM_DATA_BITS-1:0]   mem_resp_data
);

    typedef enum logic [2:0] {
        S_RUN,         // accepting requests; checks the previous one
        S_STORE_WAIT,  // store waiting for the write buffer or the SRAM port
        S_MISS_WAIT,   // read miss: wait for the write buffer to drain
        S_MISS_REQ,    // request the line
        S_MISS_RESP    // write the 4 returned beats into the banks
    } state_e;

    typedef enum logic [1:0] { WB_EMPTY, WB_REQ, WB_DATA } wb_state_e;

    // ------------------------------------------------------------ request
    // accept: this cycle's request is taken (checked next cycle).
    // capture: a request may be taken; the request registers and SRAMs use
    // this instead, because it comes from registers only (cpu_req_valid can
    // depend on the address itself, e.g. the MMIO decode). Capturing or
    // reading for a request that turns out not to be ours is harmless.
    logic        accept, capture;
    assign accept  = cpu_req_valid && cpu_advance;
    assign capture = cpu_req_pending && cpu_advance;

    // The request being checked (captured when accepted).
    logic        lookup;                 // a request was accepted last cycle
    logic [19:0] q_tag;
    logic [5:0]  q_index;
    logic [3:0]  q_word;
    logic [31:0] q_data;
    logic [3:0]  q_write;
    logic        q_store;
    assign q_store = |q_write;

    state_e      state;
    logic        store_hit_q;
    logic [1:0]  refill_cnt;
    logic [31:0] resp_q;

    // Write buffer.
    wb_state_e   wb_state;
    logic [29:0] wb_addr;
    logic [31:0] wb_data;
    logic [3:0]  wb_mask;
    logic        wb_empty;
    assign wb_empty = (wb_state == WB_EMPTY);

    // ------------------------------------------------------------ SRAMs
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] meta_dout;        // [20] valid, [19:0] tag; the rest unused
    /* verilator lint_on UNUSEDSIGNAL */
    logic [31:0] data_dout [4];
    logic        meta_valid;
    logic [19:0] meta_tag;
    assign meta_valid = meta_dout[20];
    assign meta_tag   = meta_dout[19:0];

    logic        meta_we;
    logic [3:0]  data_we;          // per bank
    logic [7:0]  data_wrow;
    logic [31:0] data_din [4];
    logic [3:0]  data_wmask [4];

    sram22_64x32m4w8 u_meta (
        .clk   (clk),
        .rstb  (~reset),
        .ce    (capture || meta_we),
        .we    (meta_we),
        .wmask (4'b1111),
        .addr  (meta_we ? q_index : cpu_req_addr[9:4]),
        .din   ({11'b0, 1'b1, q_tag}),
        .dout  (meta_dout)
    );

    for (genvar b = 0; b < 4; b++) begin : g_data
        sram22_256x32m4w8 u_data (
            .clk   (clk),
            .rstb  (~reset),
            .ce    (capture || data_we[b]),
            .we    (data_we[b]),
            .wmask (data_wmask[b]),
            .addr  (|data_we ? data_wrow : cpu_req_addr[9:2]),
            .din   (data_din[b]),
            .dout  (data_dout[b])
        );
    end

    // ------------------------------------------------------------ control
    logic hit;
    assign hit = meta_valid && (meta_tag == q_tag);

    logic checking;                      // this cycle checks a request
    assign checking = (state == S_RUN) && lookup;

    // A store finishes in its check cycle if the write buffer is free and,
    // on a hit, no other request needs the SRAM port.
    logic store_now, store_done_wait, wb_push, store_write;
    assign store_now       = checking && q_store && wb_empty && !(hit && cpu_req_pending);
    assign store_done_wait = (state == S_STORE_WAIT) && wb_empty;
    assign wb_push         = store_now || store_done_wait;
    assign store_write     = (store_now && hit) || (store_done_wait && store_hit_q);

    logic refill_beat;
    assign refill_beat = (state == S_MISS_RESP) && mem_resp_valid;

    always_comb begin
        unique case (state)
            S_RUN:   cpu_busy = checking && (q_store ? !store_now : !hit);
            default: cpu_busy = 1'b1;
        endcase
    end

    // Load data: straight from the SRAM in the check cycle of a hit, else
    // the held value.
    assign cpu_resp_data = (checking && !q_store) ? data_dout[q_word[1:0]] : resp_q;

    // SRAM writes: a refill beat writes one row of all banks; a store hit
    // writes its bytes in one bank.
    assign meta_we   = (state == S_MISS_REQ) && mem_req_ready;
    assign data_wrow = refill_beat ? {q_index, refill_cnt} : {q_index, q_word[3:2]};
    always_comb begin
        for (int b = 0; b < 4; b++) begin
            data_we[b]    = refill_beat || (store_write && q_word[1:0] == 2'(b));
            data_din[b]   = refill_beat ? mem_resp_data[32*b +: 32] : q_data;
            data_wmask[b] = refill_beat ? 4'b1111 : q_write;
        end
    end

    // Memory port: line reads for misses, single-beat writes from the write
    // buffer (never at the same time: a miss waits for the buffer to drain).
    assign mem_req_valid      = (state == S_MISS_REQ) || (wb_state == WB_REQ);
    assign mem_req_rw         = (wb_state == WB_REQ);
    assign mem_req_addr       = (wb_state == WB_REQ) ? wb_addr[29:2] : {q_tag, q_index, 2'b00};
    assign mem_req_data_valid = (wb_state != WB_EMPTY);
    assign mem_req_data_bits  = MEM_DATA_BITS'(wb_data) << (32 * wb_addr[1:0]);
    assign mem_req_data_mask  = (MEM_DATA_BITS/8)'(wb_mask) << (4 * wb_addr[1:0]);

    // ------------------------------------------------------------ state
    always_ff @(posedge clk) begin
        if (reset) begin
            state      <= S_RUN;
            lookup     <= 1'b0;
            refill_cnt <= '0;
            wb_state   <= WB_EMPTY;
        end else begin
            lookup <= accept;

            unique case (state)
                S_RUN: if (checking) begin
                    if (q_store && !store_now) state <= S_STORE_WAIT;
                    else if (!q_store && !hit) state <= wb_empty ? S_MISS_REQ : S_MISS_WAIT;
                end
                S_STORE_WAIT: if (wb_empty) state <= S_RUN;
                S_MISS_WAIT:  if (wb_empty) state <= S_MISS_REQ;
                S_MISS_REQ:   if (mem_req_ready) begin
                    state      <= S_MISS_RESP;
                    refill_cnt <= '0;
                end
                S_MISS_RESP:  if (mem_resp_valid) begin
                    refill_cnt <= refill_cnt + 2'd1;
                    if (refill_cnt == 2'd3) state <= S_RUN;
                end
                default: state <= S_RUN;
            endcase

            unique case (wb_state)
                WB_EMPTY: if (wb_push)            wb_state <= WB_REQ;
                WB_REQ:   if (mem_req_ready)      wb_state <= WB_DATA;
                WB_DATA:  if (mem_req_data_ready) wb_state <= WB_EMPTY;
                default:                          wb_state <= WB_EMPTY;
            endcase
        end
    end

    always_ff @(posedge clk) begin
        if (capture) begin
            {q_tag, q_index, q_word} <= cpu_req_addr;
            q_data  <= cpu_req_data;
            q_write <= cpu_req_write;
        end
        if (checking && q_store) store_hit_q <= hit;
        if (wb_push) begin
            wb_addr <= {q_tag, q_index, q_word};
            wb_data <= q_data;
            wb_mask <= q_write;
        end
        // Keep the load result: from the SRAM on a hit, from the matching
        // beat on a refill.
        if (refill_beat && refill_cnt == q_word[3:2])
            resp_q <= mem_resp_data[32*q_word[1:0] +: 32];
        else if (checking && !q_store)
            resp_q <= data_dout[q_word[1:0]];
    end

    // ------------------------------------------------------------ checks
`ifndef SYNTHESIS
    // The SRAM port is never asked to read and write in the same cycle.
    no_port_conflict: assert property (@(posedge clk) disable iff (reset)
        capture |-> !(meta_we || |data_we))
        else $error("cache SRAM read and write in the same cycle");

    no_accept_when_busy: assert property (@(posedge clk) disable iff (reset)
        cpu_busy |-> !capture)
        else $error("cache request accepted while busy");

    valid_implies_pending: assert property (@(posedge clk) disable iff (reset)
        cpu_req_valid |-> cpu_req_pending)
        else $error("cpu_req_valid without cpu_req_pending");
`endif

endmodule
