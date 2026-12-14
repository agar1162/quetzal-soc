// Quetzal RV32I core: top level.
//
// Current state: fetch only. The PC steps through memory 4 bytes at a time and
// each fetched instruction is printed in simulation. Nothing is executed yet.
//
// Memory interface (the testbench model is in tb/tb_top.sv):
//   * Instruction port: drive imem_addr; imem_rdata returns the word at that
//     address in the same cycle.
//   * Data port: loads are combinational like the instruction port; stores
//     commit on the rising clock edge when dmem_we is high, writing the bytes
//     enabled in dmem_wstrb.
module quetzal_core #(
    parameter logic [31:0] RESET_PC = 32'h8000_0000
) (
    input  logic        clk,
    input  logic        rst_n,      // active-low, asynchronous

    // Instruction memory
    output logic [31:0] imem_addr,
    input  logic [31:0] imem_rdata,

    // Data memory
    output logic [31:0] dmem_addr,
    output logic        dmem_re,
    output logic        dmem_we,
    output logic [3:0]  dmem_wstrb,
    output logic [31:0] dmem_wdata,
    input  logic [31:0] dmem_rdata
);

    logic [31:0] pc;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) pc <= RESET_PC;
        else        pc <= pc + 32'd4;
    end

    assign imem_addr = pc;

    Decode decode(
        .clk(clk),
        .rst(rst),
        .pc(pc),
        .inst(imem_rdata),


        .data1(),
        .data2(),
        .imm()

        .ex_pc(ex_pc),
        .ex_inst(ex_inst)
    );

    Execute execute(
        .clk(clk),
        .rst(rst),
        .inst(),

        .data1(),
        .data2(),
        .imm(),
        
    );

    Mem mem(

    );

    WB wb(

        
    );


    // Data port unused for now.
    assign dmem_addr  = '0;
    assign dmem_re    = 1'b0;
    assign dmem_we    = 1'b0;
    assign dmem_wstrb = '0;
    assign dmem_wdata = '0;

    // Keeps lint quiet about inputs not used yet; delete once the core reads them.
    logic unused;
    assign unused = ^{imem_rdata, dmem_rdata};

endmodule
