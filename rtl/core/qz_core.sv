// Quetzal RV32I core: 3-stage pipeline.
//
//   IF  - PC drives the instruction cache; the instruction arrives next cycle.
//   EX  - decode, register read (with forwarding from WB), ALU, branch
//         decision, and the data-cache request for loads/stores.
//   WB  - load data returns; result written to the register file.
//
// Taken branches and jumps resolve in EX; the instruction fetched behind them
// is replaced with a NOP. Everything advances only when !stall (a cache is
// busy).
module qz_core
    import qz_pkg::*;
#(
    parameter logic [31:0] RESET_PC = 32'h8000_0000
) (
    input  logic        clk,
    input  logic        reset,       // synchronous, active-high

    output logic [31:0] icache_addr,
    output logic        icache_re,
    input  logic [31:0] icache_dout,

    output logic [31:0] dcache_addr,
    output logic        dcache_re,
    output logic [3:0]  dcache_we,   // byte write mask
    output logic [31:0] dcache_din,
    input  logic [31:0] dcache_dout,

    input  logic        stall,
    output logic [31:0] csr          // value written to CSR tohost (0x51E), else 0
);

    // ================================================================ IF
    logic [31:0] pc, pc_next;

    always_ff @(posedge clk) begin
        if (reset)       pc <= RESET_PC;
        else if (!stall) pc <= pc_next;
    end

    assign icache_addr = pc;
    assign icache_re   = !stall;

    // ================================================================ EX
    // Pipeline state between stages (written when !stall).
    logic [31:0] ex_pc;
    logic [31:0] wb_pc, wb_inst, wb_alu_out;
    logic        wb_reg_wen, wb_kill_next;
    wb_sel_e     wb_sel;
    logic [31:0] wb_data;

    // Instruction in EX. While stalled, EX shows the WB instruction (the core
    // issues nothing while stalled, so this is harmless). After a taken
    // branch or jump, the next instruction is squashed.
    logic [31:0] ex_inst;
    always_comb begin
        if (stall)             ex_inst = wb_inst;
        else if (wb_kill_next) ex_inst = INSTR_NOP;
        else                   ex_inst = icache_dout;
    end

    logic        pc_sel, reg_wen, a_sel, b_sel, mem_write, mem_read, csr_we, csr_imm;
    imm_sel_e    imm_sel;
    alu_op_e     alu_op;
    wb_sel_e     ex_wb_sel;

    qz_control u_control (
        .inst      (ex_inst),
        .pc_sel    (pc_sel),
        .reg_wen   (reg_wen),
        .a_sel     (a_sel),
        .b_sel     (b_sel),
        .mem_write (mem_write),
        .mem_read  (mem_read),
        .csr_we    (csr_we),
        .csr_imm   (csr_imm),
        .imm_sel   (imm_sel),
        .alu_op    (alu_op),
        .wb_sel    (ex_wb_sel)
    );

    logic [31:0] imm;
    qz_imm_gen u_imm_gen (.inst(ex_inst), .imm_sel(imm_sel), .imm(imm));

    logic [4:0]  rs1, rs2, wb_rd;
    logic [31:0] rf_rdata1, rf_rdata2;
    assign rs1   = ex_inst[19:15];
    assign rs2   = ex_inst[24:20];
    assign wb_rd = wb_inst[11:7];

    qz_regfile u_regfile (
        .clk    (clk),
        .reset  (reset),
        .wen    (wb_reg_wen),
        .waddr  (wb_rd),
        .wdata  (wb_data),
        .raddr1 (rs1),
        .raddr2 (rs2),
        .rdata1 (rf_rdata1),
        .rdata2 (rf_rdata2)
    );

    // Forward the WB result to EX when it writes a register EX reads.
    logic [31:0] rs1_data, rs2_data;
    logic        wb_writes_rd;
    assign wb_writes_rd = wb_reg_wen && (wb_rd != 5'd0);
    assign rs1_data = (wb_writes_rd && wb_rd == rs1) ? wb_data : rf_rdata1;
    assign rs2_data = (wb_writes_rd && wb_rd == rs2) ? wb_data : rf_rdata2;

    // Branch decision.
    logic [2:0] funct3;
    logic       is_branch, branch_taken;
    assign funct3    = ex_inst[14:12];
    assign is_branch = (ex_inst[6:0] == OPC_BRANCH);

    always_comb begin
        unique case (funct3)
            FNC_BEQ:  branch_taken =  (rs1_data == rs2_data);
            FNC_BNE:  branch_taken =  (rs1_data != rs2_data);
            FNC_BLT:  branch_taken =  ($signed(rs1_data) <  $signed(rs2_data));
            FNC_BGE:  branch_taken =  ($signed(rs1_data) >= $signed(rs2_data));
            FNC_BLTU: branch_taken =  (rs1_data <  rs2_data);
            FNC_BGEU: branch_taken =  (rs1_data >= rs2_data);
            default:  branch_taken = 1'b0;
        endcase
        branch_taken = branch_taken && is_branch;
    end

    // ALU. Branch and jump targets are computed here too (PC + immediate).
    logic [31:0] alu_out;
    qz_alu u_alu (
        .a   (a_sel ? ex_pc : rs1_data),
        .b   (b_sel ? imm   : rs2_data),
        .op  (alu_op),
        .out (alu_out)
    );

    assign pc_next = (pc_sel || branch_taken) ? alu_out : pc + 32'd4;

    // Data-cache request. Issued once, in the cycle the instruction leaves
    // EX: while stalled, EX shows the WB instruction, and re-issuing that
    // could load from a wrong address (e.g. lw a0, 0(a0) re-run with the new
    // a0).
    logic [3:0] store_mask;

    qz_store_align u_store_align (
        .funct3   (funct3),
        .addr_low (alu_out[1:0]),
        .data     (rs2_data),
        .mask     (store_mask),
        .wdata    (dcache_din)
    );

    assign dcache_addr = {alu_out[31:2], 2'b00};
    assign dcache_re   = mem_read && !stall;
    assign dcache_we   = (mem_write && !stall) ? store_mask : 4'b0000;

    // CSR: only writes to tohost are implemented.
    logic [31:0] csr_wdata;
    assign csr_wdata = csr_imm ? {27'b0, rs1} : rs1_data;
    assign csr       = (csr_we && ex_inst[31:20] == CSR_TOHOST) ? csr_wdata : 32'b0;

    // ================================================================ EX -> WB
    always_ff @(posedge clk) begin
        if (reset) begin
            ex_pc        <= '0;
            wb_pc        <= '0;
            wb_inst      <= '0;
            wb_alu_out   <= '0;
            wb_sel       <= WB_ALU;
            wb_reg_wen   <= 1'b0;
            wb_kill_next <= 1'b0;
        end else if (!stall) begin
            ex_pc        <= pc;
            wb_pc        <= ex_pc;
            wb_inst      <= ex_inst;
            wb_alu_out   <= alu_out;
            wb_sel       <= ex_wb_sel;
            wb_reg_wen   <= reg_wen;
            wb_kill_next <= pc_sel || branch_taken;
        end
    end

    // ================================================================ WB
    logic [31:0] load_data;

    qz_load_ext u_load_ext (
        .word     (dcache_dout),
        .addr_low (wb_alu_out[1:0]),
        .funct3   (wb_inst[14:12]),
        .out      (load_data)
    );

    always_comb begin
        unique case (wb_sel)
            WB_MEM:  wb_data = load_data;
            WB_PC4:  wb_data = wb_pc + 32'd4;
            default: wb_data = wb_alu_out;
        endcase
    end

    // ================================================================ checks
`ifndef SYNTHESIS
    store_mask_ok: assert property (@(posedge clk) disable iff (reset)
        (|dcache_we) |-> (funct3 == FNC_SW ? dcache_we == 4'b1111 :
                          funct3 == FNC_SH ? dcache_we inside {4'b0011, 4'b1100} :
                                             $onehot(dcache_we)))
        else $error("bad store mask %b for funct3 %0d", dcache_we, funct3);

    lb_sign_ext_ok: assert property (@(posedge clk) disable iff (reset)
        (wb_sel == WB_MEM && wb_inst[14:12] == FNC_LB) |-> (wb_data[31] == wb_data[7]))
        else $error("lb not sign-extended: wb_data = 0x%h", wb_data);

    lh_sign_ext_ok: assert property (@(posedge clk) disable iff (reset)
        (wb_sel == WB_MEM && wb_inst[14:12] == FNC_LH) |-> (wb_data[31] == wb_data[15]))
        else $error("lh not sign-extended: wb_data = 0x%h", wb_data);
`endif

endmodule
