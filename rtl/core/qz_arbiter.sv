// Main-memory arbiter: the instruction cache has priority. Responses are
// routed back by tag (0 = icache, 1 = dcache).
module qz_arbiter
    import qz_pkg::*;
(
    input  logic                     ic_req_valid,
    output logic                     ic_req_ready,
    input  logic [MEM_ADDR_BITS-1:0] ic_req_addr,
    output logic                     ic_resp_valid,

    input  logic                     dc_req_valid,
    output logic                     dc_req_ready,
    input  logic                     dc_req_rw,
    input  logic [MEM_ADDR_BITS-1:0] dc_req_addr,
    output logic                     dc_resp_valid,

    output logic                     mem_req_valid,
    input  logic                     mem_req_ready,
    output logic                     mem_req_rw,
    output logic [MEM_ADDR_BITS-1:0] mem_req_addr,
    output logic [MEM_TAG_BITS-1:0]  mem_req_tag,
    input  logic                     mem_resp_valid,
    input  logic [MEM_TAG_BITS-1:0]  mem_resp_tag
);

    localparam logic [MEM_TAG_BITS-1:0] TAG_IC = 'd0;
    localparam logic [MEM_TAG_BITS-1:0] TAG_DC = 'd1;

    assign ic_req_ready  = mem_req_ready;
    assign dc_req_ready  = mem_req_ready && !ic_req_valid;

    assign mem_req_valid = ic_req_valid || dc_req_valid;
    assign mem_req_rw    = ic_req_valid ? 1'b0        : dc_req_rw;
    assign mem_req_addr  = ic_req_valid ? ic_req_addr : dc_req_addr;
    assign mem_req_tag   = ic_req_valid ? TAG_IC      : TAG_DC;

    assign ic_resp_valid = mem_resp_valid && (mem_resp_tag == TAG_IC);
    assign dc_resp_valid = mem_resp_valid && (mem_resp_tag == TAG_DC);

endmodule
