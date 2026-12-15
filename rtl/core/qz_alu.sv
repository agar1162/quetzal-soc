// Arithmetic logic unit.
module qz_alu
    import qz_pkg::*;
(
    input  logic [31:0] a,
    input  logic [31:0] b,
    input  alu_op_e     op,
    output logic [31:0] out
);

    always_comb begin
        unique case (op)
            ALU_ADD:    out = a + b;
            ALU_SUB:    out = a - b;
            ALU_AND:    out = a & b;
            ALU_OR:     out = a | b;
            ALU_XOR:    out = a ^ b;
            ALU_SLT:    out = {31'b0, $signed(a) < $signed(b)};
            ALU_SLTU:   out = {31'b0, a < b};
            ALU_SLL:    out = a << b[4:0];
            ALU_SRA:    out = $signed(a) >>> b[4:0];
            ALU_SRL:    out = a >> b[4:0];
            ALU_COPY_B: out = b;
            default:    out = 32'b0;
        endcase
    end

endmodule
