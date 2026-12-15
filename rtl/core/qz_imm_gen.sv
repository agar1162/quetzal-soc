// Immediate generator: sign-extended immediate for each instruction format.
module qz_imm_gen
    import qz_pkg::*;
(
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] inst,      // the opcode bits are not part of any immediate
    /* verilator lint_on UNUSEDSIGNAL */
    input  imm_sel_e    imm_sel,
    output logic [31:0] imm
);

    always_comb begin
        unique case (imm_sel)
            IMM_I:   imm = {{21{inst[31]}}, inst[30:20]};
            IMM_S:   imm = {{21{inst[31]}}, inst[30:25], inst[11:7]};
            IMM_B:   imm = {{20{inst[31]}}, inst[7], inst[30:25], inst[11:8], 1'b0};
            IMM_U:   imm = {inst[31:12], 12'b0};
            IMM_J:   imm = {{12{inst[31]}}, inst[19:12], inst[20], inst[30:21], 1'b0};
            default: imm = 32'b0;
        endcase
    end

endmodule
