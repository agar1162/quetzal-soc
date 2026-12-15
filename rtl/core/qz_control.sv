// Main decoder: control signals and ALU operation for the instruction in EX.
module qz_control
    import qz_pkg::*;
(
    /* verilator lint_off UNUSEDSIGNAL */
    input  logic [31:0] inst,      // only the opcode, funct3 and bit 30 matter
    /* verilator lint_on UNUSEDSIGNAL */
    output logic        pc_sel,     // jump: next PC = ALU result
    output logic        reg_wen,
    output logic        a_sel,      // ALU A: 0 = rs1, 1 = PC
    output logic        b_sel,      // ALU B: 0 = rs2, 1 = immediate
    output logic        mem_write,
    output logic        mem_read,
    output logic        csr_we,
    output logic        csr_imm,    // csrwi: write data is the rs1 field
    output imm_sel_e    imm_sel,
    output alu_op_e     alu_op,
    output wb_sel_e     wb_sel
);

    logic [6:0] opcode;
    logic [2:0] funct3;
    logic       alt;                // inst[30]: SUB / SRA
    assign opcode = inst[6:0];
    assign funct3 = inst[14:12];
    assign alt    = inst[30];

    always_comb begin
        pc_sel    = 1'b0;
        reg_wen   = 1'b0;
        a_sel     = 1'b0;
        b_sel     = 1'b0;
        mem_write = 1'b0;
        mem_read  = 1'b0;
        csr_we    = 1'b0;
        csr_imm   = 1'b0;
        imm_sel   = IMM_I;
        wb_sel    = WB_ALU;

        unique case (opcode)
            OPC_ARI_RTYPE: begin reg_wen = 1'b1; end
            OPC_ARI_ITYPE: begin reg_wen = 1'b1; b_sel = 1'b1; end
            OPC_LOAD:      begin reg_wen = 1'b1; b_sel = 1'b1; mem_read = 1'b1; wb_sel = WB_MEM; end
            OPC_STORE:     begin b_sel = 1'b1; mem_write = 1'b1; imm_sel = IMM_S; end
            OPC_LUI:       begin reg_wen = 1'b1; b_sel = 1'b1; imm_sel = IMM_U; end
            OPC_AUIPC:     begin reg_wen = 1'b1; a_sel = 1'b1; b_sel = 1'b1; imm_sel = IMM_U; end
            OPC_BRANCH:    begin a_sel = 1'b1; b_sel = 1'b1; imm_sel = IMM_B; end
            OPC_JAL:       begin reg_wen = 1'b1; a_sel = 1'b1; b_sel = 1'b1; imm_sel = IMM_J;
                                 pc_sel = 1'b1; wb_sel = WB_PC4; end
            OPC_JALR:      begin reg_wen = 1'b1; b_sel = 1'b1; pc_sel = 1'b1; wb_sel = WB_PC4; end
            OPC_CSR: begin
                csr_we  = (funct3 == FNC_CSRRW) || (funct3 == FNC_CSRRWI);
                csr_imm = (funct3 == FNC_CSRRWI);
            end
            default: ;     // fence and anything unsupported: no-op
        endcase
    end

    always_comb begin
        unique case (opcode)
            OPC_LUI: alu_op = ALU_COPY_B;
            OPC_AUIPC, OPC_JAL, OPC_JALR, OPC_BRANCH, OPC_LOAD, OPC_STORE: alu_op = ALU_ADD;
            OPC_ARI_RTYPE, OPC_ARI_ITYPE: begin
                unique case (funct3)
                    // Only R-type has SUB; I-type bit 30 is part of the immediate.
                    FNC_ADD_SUB: alu_op = (alt && opcode == OPC_ARI_RTYPE) ? ALU_SUB : ALU_ADD;
                    FNC_SLL:     alu_op = ALU_SLL;
                    FNC_SLT:     alu_op = ALU_SLT;
                    FNC_SLTU:    alu_op = ALU_SLTU;
                    FNC_XOR:     alu_op = ALU_XOR;
                    FNC_SRL_SRA: alu_op = alt ? ALU_SRA : ALU_SRL;
                    FNC_OR:      alu_op = ALU_OR;
                    FNC_AND:     alu_op = ALU_AND;
                endcase
            end
            default: alu_op = ALU_XXX;
        endcase
    end

endmodule
