// Main-memory model: the EECS 151 ExtMemModel protocol, cycle for cycle,
// backed by 1 MiB of RAM at MEM_BASE stored as 32-bit words (so the program
// image loads with one $readmemh, one word per line).
//
// Protocol (128-bit beats, mem_req_addr is a 16-byte-beat address):
//   * Read:  request accepted when mem_req_valid && mem_req_ready. The low 2
//            bits of the address are ignored; the 4 beats of the 64-byte line
//            come back on mem_resp_valid in 4 consecutive cycles, starting the
//            cycle after the request.
//   * Write: request accepted the same way with mem_req_rw = 1, then one beat
//            of data is written (byte mask mem_req_data_mask) when
//            mem_req_data_valid && mem_req_data_ready. No response.

module tb_ext_mem
    import qz_pkg::*;
#(
    parameter logic [31:0] MEM_BASE  = 32'h8000_0000,
    parameter int unsigned MEM_WORDS = (1 << 20) / 4
) (
    input  logic                          clk,
    input  logic                          rst_n,

    input  logic                          mem_req_valid,
    output logic                          mem_req_ready,
    input  logic                          mem_req_rw,
    input  logic [MEM_ADDR_BITS-1:0]     mem_req_addr,
    input  logic [MEM_TAG_BITS-1:0]      mem_req_tag,

    input  logic                          mem_req_data_valid,
    output logic                          mem_req_data_ready,
    input  logic [MEM_DATA_BITS-1:0]     mem_req_data_bits,
    input  logic [(MEM_DATA_BITS/8)-1:0] mem_req_data_mask,

    output logic                          mem_resp_valid,
    output logic [MEM_DATA_BITS-1:0]     mem_resp_data,
    output logic [MEM_TAG_BITS-1:0]      mem_resp_tag
);

    
    logic [31:0] mem [MEM_WORDS];

    logic                      busy, busy_rw;
    logic [1:0]                cnt;
    logic [MEM_TAG_BITS-1:0]  tag;
    logic [MEM_ADDR_BITS-1:0] addr;

    assign mem_req_ready      = !busy;
    assign mem_req_data_ready = busy && busy_rw;

    logic do_write, do_read;
    assign do_write = mem_req_data_valid && mem_req_data_ready;
    assign do_read  = (mem_req_valid && mem_req_ready && !mem_req_rw) || (busy && !busy_rw);

    // Beat being accessed this cycle: reads count through the line, writes
    // use the exact beat address.
    logic [MEM_ADDR_BITS-1:0] beat;
    always_comb begin
        if (!busy)         beat = {mem_req_addr[MEM_ADDR_BITS-1:2], cnt};
        else if (do_write) beat = addr;
        else               beat = {addr[MEM_ADDR_BITS-1:2], cnt};
    end

    // Word index of the beat's first word; out of range if not in RAM.
    logic [31:0] byte_off;
    logic        in_ram;
    assign byte_off = {beat, 4'b0000} - MEM_BASE;
    assign in_ram   = byte_off < MEM_WORDS * 4;

    function automatic logic [MEM_DATA_BITS-1:0] read_beat(logic [31:0] off, logic ok);
        logic [MEM_DATA_BITS-1:0] d;
        for (int w = 0; w < 4; w++)
            d[32*w +: 32] = ok ? mem[(off >> 2) + w] : 32'h0;
        return d;
    endfunction

    always_ff @(posedge clk) begin
        if (!rst_n) begin
            busy           <= 1'b0;
            cnt            <= '0;
            mem_resp_valid <= 1'b0;
        end else begin
            if ((do_read && cnt == 2'd3) || do_write) busy <= 1'b0;
            else if (mem_req_valid && mem_req_ready)             busy <= 1'b1;

            if (do_read) cnt <= cnt + 2'd1;
            mem_resp_valid <= do_read;
        end

        if (!busy && mem_req_valid) begin
            busy_rw <= mem_req_rw;
            tag     <= mem_req_tag;
            addr    <= mem_req_addr;
        end

        if (do_write && rst_n) begin
            if (in_ram) begin
                for (int b = 0; b < MEM_DATA_BITS / 8; b++)
                    if (mem_req_data_mask[b])
                        mem[(byte_off >> 2) + b / 4][8*(b%4) +: 8] <= mem_req_data_bits[8*b +: 8];
            end else begin
                $display("[tb] WARNING: write to unmapped address 0x%08h", {beat, 4'b0000});
            end
        end else begin
            mem_resp_data <= read_beat(byte_off, in_ram);
        end

        mem_resp_tag <= busy ? tag : mem_req_tag;
    end

endmodule
