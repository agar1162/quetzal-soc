// 32 x 32-bit register file: two combinational read ports, one write port.
// x0 is never written, so it always reads 0.
module qz_regfile (
    input  logic        clk,
    input  logic        reset,
    input  logic        wen,
    input  logic [4:0]  waddr,
    input  logic [31:0] wdata,
    input  logic [4:0]  raddr1,
    input  logic [4:0]  raddr2,
    output logic [31:0] rdata1,
    output logic [31:0] rdata2
);

    logic [31:0] regs [32];

    always_ff @(posedge clk) begin
        if (reset)                         regs <= '{default: '0};
        else if (wen && waddr != 5'd0)     regs[waddr] <= wdata;
    end

    assign rdata1 = regs[raddr1];
    assign rdata2 = regs[raddr2];

`ifndef SYNTHESIS
    x0_is_zero: assert property (@(posedge clk) disable iff (reset) regs[0] == 32'b0)
        else $error("x0 must be 0");
`endif

endmodule
