// Direct-mapped cache: 64 lines x 64 bytes (4 KiB), write-through and
// no-write-allocate (a store invalidates the line and goes straight to
// memory).
//
// CPU side: word addresses. A request is accepted when cpu_req_valid and the
// cache is idle (cpu_req_ready); read data appears on cpu_resp_data when the
// cache returns to idle and holds until the next read.
//
// Storage (Sram22 macros, one-cycle synchronous read):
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
    output logic                       cpu_req_ready,
    input  logic [29:0]                cpu_req_addr,
    input  logic [31:0]                cpu_req_data,
    input  logic [3:0]                 cpu_req_write,   // byte mask; 0 = read
    output logic                       cpu_resp_valid,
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

    typedef enum logic [3:0] {
        IDLE,
        CACHE_READ,        // compare tag
        CACHE_HIT,         // data row ready: respond
        MEM_REQ_READ,      // miss: request the line
        MEM_RESP_READ,     // write the 4 returned beats into the banks
        META_UPDATE,       // wait for the new tag to read back, then retry
        CACHE_WRITE,       // store: invalidate the line, send the write
        MEM_REQ_WRITE,
        MEM_RESP_WRITE
    } state_e;

    // ------------------------------------------------------------ state
    state_e      state, state_d;
    logic [1:0]  refill_cnt, refill_cnt_d;

    // The request, captured when accepted.
    logic [19:0] req_tag, req_tag_d;
    logic [5:0]  req_index, req_index_d;
    logic [3:0]  req_word, req_word_d;
    logic [31:0] req_data, req_data_d;
    logic [3:0]  req_write, req_write_d;

    // Registered outputs.
    logic                     resp_valid_d;
    logic [31:0]              resp_data_d;
    logic                     mem_req_valid_d, mem_req_rw_d, mem_req_data_valid_d;
    logic [MEM_ADDR_BITS-1:0] mem_req_addr_d;
    logic [MEM_DATA_BITS-1:0] mem_req_data_bits_d;
    logic [MEM_DATA_BITS/8-1:0] mem_req_data_mask_d;

    // SRAM controls (registered).
    logic        meta_we, meta_we_d;
    logic [31:0] meta_din, meta_din_d;
    logic        data_we, data_we_d;
    logic [7:0]  data_addr, data_addr_d;
    logic [31:0] data_din [4], data_din_d [4];

    // ------------------------------------------------------------ SRAMs
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] meta_dout;        // [20] valid, [19:0] tag; the rest unused
    /* verilator lint_on UNUSEDSIGNAL */
    logic [31:0] data_dout [4];
    logic        meta_valid;
    logic [19:0] meta_tag;
    assign meta_valid = meta_dout[20];
    assign meta_tag   = meta_dout[19:0];

    sram22_64x32m4w8 u_meta (
        .clk   (clk),
        .rstb  (~reset),
        .ce    (1'b1),
        .we    (meta_we),
        .wmask (4'b1111),
        .addr  (req_index_d),      // next index, so the tag is ready a cycle later
        .din   (meta_din),
        .dout  (meta_dout)
    );

    for (genvar b = 0; b < 4; b++) begin : g_data
        sram22_256x32m4w8 u_data (
            .clk   (clk),
            .rstb  (~reset),
            .ce    (1'b1),
            .we    (data_we),
            .wmask (4'b1111),
            .addr  (data_addr),
            .din   (data_din[b]),
            .dout  (data_dout[b])
        );
    end

    // ------------------------------------------------------------ FSM
    logic hit;
    assign hit = meta_valid && (meta_tag == req_tag);
    assign cpu_req_ready = (state == IDLE);

    always_comb begin
        state_d      = state;
        refill_cnt_d = refill_cnt;
        req_tag_d    = req_tag;
        req_index_d  = req_index;
        req_word_d   = req_word;
        req_data_d   = req_data;
        req_write_d  = req_write;

        resp_valid_d         = 1'b0;
        resp_data_d          = cpu_resp_data;
        mem_req_valid_d      = 1'b0;
        mem_req_rw_d         = mem_req_rw;
        mem_req_addr_d       = mem_req_addr;
        mem_req_data_valid_d = 1'b0;
        mem_req_data_bits_d  = mem_req_data_bits;
        mem_req_data_mask_d  = mem_req_data_mask;

        meta_we_d   = 1'b0;
        meta_din_d  = meta_din;
        data_we_d   = 1'b0;
        data_addr_d = data_addr;
        data_din_d  = data_din;

        unique case (state)
            IDLE: if (cpu_req_valid) begin
                {req_tag_d, req_index_d, req_word_d} = cpu_req_addr;
                req_data_d  = cpu_req_data;
                req_write_d = cpu_req_write;
                if (cpu_req_write == 4'b0000) begin
                    data_addr_d = {cpu_req_addr[9:4], cpu_req_addr[3:2]};
                    state_d     = CACHE_READ;
                end else begin
                    state_d     = CACHE_WRITE;
                end
            end

            CACHE_READ: begin
                if (hit) begin
                    data_addr_d = {req_index, req_word[3:2]};
                    state_d     = CACHE_HIT;
                end else begin
                    state_d     = MEM_REQ_READ;
                end
            end

            CACHE_HIT: begin
                resp_data_d  = data_dout[req_word[1:0]];
                resp_valid_d = 1'b1;
                state_d      = IDLE;
            end

            MEM_REQ_READ: begin
                mem_req_valid_d = 1'b1;
                mem_req_rw_d    = 1'b0;
                mem_req_addr_d  = {req_tag, req_index, 2'b00};
                if (mem_req_ready) begin
                    meta_din_d = {11'b0, 1'b1, req_tag};
                    meta_we_d  = 1'b1;
                    state_d    = MEM_RESP_READ;
                end
            end

            MEM_RESP_READ: begin
                mem_req_valid_d = 1'b1;
                if (mem_resp_valid) begin
                    mem_req_valid_d = 1'b0;
                    data_we_d       = 1'b1;
                    data_addr_d     = {req_index, refill_cnt};
                    for (int b = 0; b < 4; b++) data_din_d[b] = mem_resp_data[32*b +: 32];
                    refill_cnt_d    = refill_cnt + 2'd1;
                    if (refill_cnt == 2'd3) state_d = META_UPDATE;
                end
            end

            META_UPDATE: begin
                if (meta_tag == req_tag) begin
                    data_addr_d = {req_index, req_word[3:2]};
                    state_d     = CACHE_READ;
                end
            end

            CACHE_WRITE: begin
                meta_din_d           = {11'b0, 1'b0, req_tag};
                meta_we_d            = 1'b1;
                mem_req_valid_d      = 1'b1;
                mem_req_rw_d         = 1'b1;
                mem_req_addr_d       = {req_tag, req_index, req_word[3:2]};
                mem_req_data_valid_d = 1'b1;
                mem_req_data_bits_d  = MEM_DATA_BITS'(req_data) << (32 * req_word[1:0]);
                mem_req_data_mask_d  = (MEM_DATA_BITS/8)'(req_write) << (4 * req_word[1:0]);
                state_d              = MEM_REQ_WRITE;
            end

            MEM_REQ_WRITE: begin
                if (mem_req_ready) begin
                    mem_req_data_valid_d = 1'b1;
                    state_d              = MEM_RESP_WRITE;
                end else begin
                    mem_req_valid_d      = 1'b1;
                    mem_req_rw_d         = 1'b1;
                end
            end

            MEM_RESP_WRITE: begin
                mem_req_data_valid_d = 1'b1;
                if (mem_req_data_ready) begin
                    mem_req_data_valid_d = 1'b0;
                    resp_valid_d         = 1'b1;
                    state_d              = IDLE;
                end
            end

            default: state_d = IDLE;
        endcase
    end

    always_ff @(posedge clk) begin
        if (reset) begin
            state              <= IDLE;
            refill_cnt         <= '0;
            req_tag            <= '0;
            req_index          <= '0;
            req_word           <= '0;
            req_data           <= '0;
            req_write          <= '0;
            cpu_resp_valid     <= 1'b0;
            cpu_resp_data      <= '0;
            mem_req_valid      <= 1'b0;
            mem_req_rw         <= 1'b0;
            mem_req_addr       <= '0;
            mem_req_data_valid <= 1'b0;
            mem_req_data_bits  <= '0;
            mem_req_data_mask  <= '0;
            meta_we            <= 1'b0;
            meta_din           <= '0;
            data_we            <= 1'b0;
            data_addr          <= '0;
            data_din           <= '{default: '0};
        end else begin
            state              <= state_d;
            refill_cnt         <= refill_cnt_d;
            req_tag            <= req_tag_d;
            req_index          <= req_index_d;
            req_word           <= req_word_d;
            req_data           <= req_data_d;
            req_write          <= req_write_d;
            cpu_resp_valid     <= resp_valid_d;
            cpu_resp_data      <= resp_data_d;
            mem_req_valid      <= mem_req_valid_d;
            mem_req_rw         <= mem_req_rw_d;
            mem_req_addr       <= mem_req_addr_d;
            mem_req_data_valid <= mem_req_data_valid_d;
            mem_req_data_bits  <= mem_req_data_bits_d;
            mem_req_data_mask  <= mem_req_data_mask_d;
            meta_we            <= meta_we_d;
            meta_din           <= meta_din_d;
            data_we            <= data_we_d;
            data_addr          <= data_addr_d;
            data_din           <= data_din_d;
        end
    end

endmodule
