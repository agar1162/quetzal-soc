module quetzal_top #(
    parameter logic [31:0] RESET_PC = 32'h8000_0000
) (
    input  logic        clk,
    input  logic        rst_n,

    // Memory side: what the testbench connects to
    output logic        imem_mem_req,
    output logic [31:0] imem_mem_addr,
    input  logic [31:0] imem_mem_rdata,
    input  logic        imem_mem_ready,

    output logic        dmem_mem_req,
    output logic        dmem_mem_we,
    output logic [3:0]  dmem_mem_wstrb,
    output logic [31:0] dmem_mem_addr,
    output logic [31:0] dmem_mem_wdata,
    input  logic [31:0] dmem_mem_rdata,
    input  logic        dmem_mem_ready
);

    // Core <-> caches
    logic        imem_req, imem_ready;
    logic [31:0] imem_addr, imem_rdata;
    logic        dmem_req, dmem_we, dmem_ready;
    logic [3:0]  dmem_wstrb;
    logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;

    quetzal_core #(.RESET_PC(RESET_PC)) cpu (
        .clk, .rst_n,
        .imem_req, .imem_addr, .imem_rdata, .imem_ready,
        .dmem_req, .dmem_we, .dmem_wstrb, .dmem_addr, .dmem_wdata,
        .dmem_rdata, .dmem_ready
    );


    cache #(.WRITABLE(1'b0)) icache (
        .clk, .rst_n,
        .cpu_req(imem_req), .cpu_we(1'b0), .cpu_wstrb(4'b0),
        .cpu_addr(imem_addr), .cpu_wdata(32'b0),
        .cpu_rdata(imem_rdata), .cpu_ready(imem_ready),
        .mem_req(imem_mem_req), .mem_we(), .mem_wstrb(), .mem_addr(imem_mem_addr),
        .mem_wdata(), .mem_rdata(imem_mem_rdata), .mem_ready(imem_mem_ready)
    );

    cache #(.WRITABLE(1'b1)) dcache (
        .clk, .rst_n,
        .cpu_req(dmem_req), .cpu_we(dmem_we), .cpu_wstrb(dmem_wstrb),
        .cpu_addr(dmem_addr), .cpu_wdata(dmem_wdata),
        .cpu_rdata(dmem_rdata), .cpu_ready(dmem_ready),
        .mem_req(dmem_mem_req), .mem_we(dmem_mem_we), .mem_wstrb(dmem_mem_wstrb),
        .mem_addr(dmem_mem_addr), .mem_wdata(dmem_mem_wdata),
        .mem_rdata(dmem_mem_rdata), .mem_ready(dmem_mem_ready)
    );

    arbiter riscv_arbiter (

    );


endmodule