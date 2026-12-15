// Load extraction: select the loaded byte/halfword from the memory word and
// sign- or zero-extend it, from funct3 and the low address bits.
module qz_load_ext
    import qz_pkg::*;
(
    input  logic [31:0] word,
    input  logic [1:0]  addr_low,
    input  logic [2:0]  funct3,
    output logic [31:0] out
);

    logic [7:0]  byte_sel;
    logic [15:0] half_sel;
    assign byte_sel = word[8*addr_low +: 8];
    assign half_sel = addr_low[1] ? word[31:16] : word[15:0];

    always_comb begin
        unique case (funct3)
            FNC_LB:  out = {{24{byte_sel[7]}}, byte_sel};
            FNC_LBU: out = {24'b0, byte_sel};
            FNC_LH:  out = {{16{half_sel[15]}}, half_sel};
            FNC_LHU: out = {16'b0, half_sel};
            FNC_LW:  out = word;
            default: out = 32'b0;
        endcase
    end

endmodule
