// Store alignment: place store data on the right byte lanes of the word and
// set the byte write mask, from funct3 and the low address bits.
module qz_store_align
    import qz_pkg::*;
(
    input  logic [2:0]  funct3,
    input  logic [1:0]  addr_low,
    input  logic [31:0] data,
    output logic [3:0]  mask,
    output logic [31:0] wdata
);

    always_comb begin
        unique case (funct3)
            FNC_SB: begin wdata = {4{data[7:0]}};  mask = 4'b0001 << addr_low; end
            FNC_SH: begin wdata = {2{data[15:0]}}; mask = addr_low[1] ? 4'b1100 : 4'b0011; end
            FNC_SW: begin wdata = data;            mask = 4'b1111; end
            default: begin wdata = 32'b0;          mask = 4'b0000; end
        endcase
    end

endmodule
