// Quetzal SoC top: the core, instruction and data caches, the main-memory
// arbiter, and an uncached MMIO port.
//
//              +-- u_icache --+
//   u_core ----+              +-- u_arbiter <--> main memory (mem_req_*)
//              +-- u_dcache --+
//              |
//              +-- mmio_* (addresses 0x1xxx_xxxx: TOHOST, console, cycle counter)
//
// Main memory speaks the 128-bit, 4-beat protocol of the EECS 151
// ExtMemModel (the testbench model is tb/tb_ext_mem.sv).
//
// MMIO skips the caches: a cached cycle counter would read stale values. The
// core issues each access once, in the cycle the pipeline advances, and read
// data is registered to match the caches' one-cycle read latency.
module qz_top
    import qz_pkg::*;
#(
    parameter logic [31:0] RESET_PC   = 32'h8000_0000,
    parameter int          BP_ENTRIES = 16      // branch predictor size, 0 = none
) (
    input  logic                       clk,
    input  logic                       rst_n,     // active-low

    // Main memory
    output logic                       mem_req_valid,
    input  logic                       mem_req_ready,
    output logic                       mem_req_rw,
    output logic [MEM_ADDR_BITS-1:0]   mem_req_addr,
    output logic [MEM_TAG_BITS-1:0]    mem_req_tag,
    output logic                       mem_req_data_valid,
    input  logic                       mem_req_data_ready,
    output logic [MEM_DATA_BITS-1:0]   mem_req_data_bits,
    output logic [MEM_DATA_BITS/8-1:0] mem_req_data_mask,
    input  logic                       mem_resp_valid,
    input  logic [MEM_TAG_BITS-1:0]    mem_resp_tag,
    input  logic [MEM_DATA_BITS-1:0]   mem_resp_data,

    // Uncached MMIO (read data the same cycle)
    output logic [31:0]                mmio_addr,
    output logic                       mmio_re,
    output logic                       mmio_we,
    output logic [3:0]                 mmio_wstrb,
    output logic [31:0]                mmio_wdata,
    input  logic [31:0]                mmio_rdata,

    // csrw to CSR 0x51E (tohost), as in the 151 test environment
    output logic [31:0]                csr
);

    logic reset;                 // the core and caches use synchronous active-high reset
    assign reset = ~rst_n;

    // ------------------------------------------------------------ core
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] icache_addr;      // word-aligned: [1:0] unused
    /* verilator lint_on UNUSEDSIGNAL */
    logic [31:0] icache_dout;
    logic        icache_re;
    logic [31:0] dcache_addr, dcache_din, dcache_dout;
    logic [3:0]  dcache_we;
    logic        dcache_re, dcache_pending;
    logic        stall;

    qz_core #(.RESET_PC(RESET_PC), .BP_ENTRIES(BP_ENTRIES)) u_core (
        .clk, .reset,
        .icache_addr, .icache_re, .icache_dout,
        .dcache_addr, .dcache_re, .dcache_we, .dcache_din, .dcache_pending, .dcache_dout,
        .stall, .csr
    );

    // ------------------------------------------------------------ MMIO split
    logic is_mmio;
    assign is_mmio = (dcache_addr[31:28] == 4'h1);

    assign mmio_addr  = dcache_addr;
    // The core's requests are "wanted"; they happen in a cycle without stall.
    assign mmio_re    = is_mmio && dcache_re && !stall;
    assign mmio_we    = is_mmio && (|dcache_we) && !stall;
    assign mmio_wstrb = dcache_we;
    assign mmio_wdata = dcache_din;

    logic        mmio_sel_q;
    logic [31:0] mmio_rdata_q, dc_rdata;

    always_ff @(posedge clk) begin
        if (reset) begin
            mmio_sel_q   <= 1'b0;
            mmio_rdata_q <= '0;
        end else if (!stall) begin
            mmio_sel_q   <= mmio_re;
            mmio_rdata_q <= mmio_rdata;
        end
    end

    assign dcache_dout = mmio_sel_q ? mmio_rdata_q : dc_rdata;

    // ------------------------------------------------------------ caches
    logic                     ic_busy, dc_busy;
    logic                     ic_mem_req_valid, ic_mem_req_ready, ic_mem_resp_valid;
    logic [MEM_ADDR_BITS-1:0] ic_mem_req_addr;
    logic                     dc_mem_req_valid, dc_mem_req_ready, dc_mem_req_rw, dc_mem_resp_valid;
    logic [MEM_ADDR_BITS-1:0] dc_mem_req_addr;

    assign stall = ic_busy || dc_busy;

    qz_cache u_icache (
        .clk, .reset,
        .cpu_req_valid      (icache_re),
        .cpu_req_pending    (icache_re),
        .cpu_advance        (!stall),
        .cpu_busy           (ic_busy),
        .cpu_req_addr       (icache_addr[31:2]),
        .cpu_req_data       (32'b0),
        .cpu_req_write      (4'b0000),
        .cpu_resp_data      (icache_dout),
        .mem_req_valid      (ic_mem_req_valid),
        .mem_req_ready      (ic_mem_req_ready),
        .mem_req_addr       (ic_mem_req_addr),
        .mem_req_rw         (),
        .mem_req_data_valid (),
        .mem_req_data_ready (1'b0),
        .mem_req_data_bits  (),
        .mem_req_data_mask  (),
        .mem_resp_valid     (ic_mem_resp_valid),
        .mem_resp_data      (mem_resp_data)
    );

    qz_cache u_dcache (
        .clk, .reset,
        .cpu_req_valid      ((dcache_re || |dcache_we) && !is_mmio),
        .cpu_req_pending    (dcache_pending),
        .cpu_advance        (!stall),
        .cpu_busy           (dc_busy),
        .cpu_req_addr       (dcache_addr[31:2]),
        .cpu_req_data       (dcache_din),
        .cpu_req_write      (dcache_we),
        .cpu_resp_data      (dc_rdata),
        .mem_req_valid      (dc_mem_req_valid),
        .mem_req_ready      (dc_mem_req_ready),
        .mem_req_addr       (dc_mem_req_addr),
        .mem_req_rw         (dc_mem_req_rw),
        .mem_req_data_valid (mem_req_data_valid),
        .mem_req_data_ready (mem_req_data_ready),
        .mem_req_data_bits  (mem_req_data_bits),
        .mem_req_data_mask  (mem_req_data_mask),
        .mem_resp_valid     (dc_mem_resp_valid),
        .mem_resp_data      (mem_resp_data)
    );

    // ------------------------------------------------------------ arbiter
    qz_arbiter u_arbiter (
        .ic_req_valid  (ic_mem_req_valid),
        .ic_req_ready  (ic_mem_req_ready),
        .ic_req_addr   (ic_mem_req_addr),
        .ic_resp_valid (ic_mem_resp_valid),
        .dc_req_valid  (dc_mem_req_valid),
        .dc_req_ready  (dc_mem_req_ready),
        .dc_req_rw     (dc_mem_req_rw),
        .dc_req_addr   (dc_mem_req_addr),
        .dc_resp_valid (dc_mem_resp_valid),
        .mem_req_valid, .mem_req_ready, .mem_req_rw, .mem_req_addr, .mem_req_tag,
        .mem_resp_valid, .mem_resp_tag
    );

endmodule
