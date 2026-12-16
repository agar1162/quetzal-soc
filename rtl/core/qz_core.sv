// Quetzal RV32I core: classic 5-stage pipeline.
//
//   IF  - PC drives the instruction cache; the branch target buffer is looked
//         up with the same PC. The instruction arrives at the next advance.
//   ID  - decode, immediate, register read (bypassed from WB), and load-use
//         hazard detection.
//   EX  - operand forwarding from MEM and WB, ALU, branch decision, redirect
//         on a misprediction, predictor training. Loads and stores are sent
//         to the data cache here; its SRAMs take the address at the clock
//         edge, so the access itself happens in MEM.
//   MEM - the data cache checks the tag; load data arrives during MEM and
//         is registered into WB.
//   WB  - load extraction and register write.
//
// Caches: requests are "wanted" signals (icache_re, dcache_re/we); the top
// level accepts them only when !stall. Hits take one cycle, so the pipeline
// stalls only on misses and write-buffer waits.
//
// The whole pipeline advances only when !stall (a cache is busy). Hazards:
//   - ALU results forward MEM -> EX and WB -> EX; WB also bypasses into ID.
//   - A load followed by a use holds IF/ID for one cycle (a bubble in EX),
//     then forwards from WB.
//   - Branches and jumps resolve in EX. On a misprediction the instruction
//     in ID and the one being fetched are squashed (2 slots) and fetch
//     restarts at the correct PC.
//
// Branch prediction (BP_ENTRIES > 0): a direct-mapped branch target buffer
// with a 2-bit saturating counter per entry; on a predicted-taken hit, fetch
// continues at the stored target. With BP_ENTRIES = 0 every branch/jump is
// predicted not taken.
module qz_core
    import qz_pkg::*;
#(
    parameter logic [31:0] RESET_PC   = 32'h8000_0000,
    parameter int          BP_ENTRIES = 16          // 0 = no predictor; else a power of 2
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
    output logic        dcache_pending,  // EX holds a load or store (from registers only)
    input  logic [31:0] dcache_dout,

    input  logic        stall,
    output logic [31:0] csr          // value written to CSR tohost (0x51E), else 0
);

    // Signals that cross stages, declared up front.
    logic        mispredict;         // EX: redirect fetch, squash ID and IF
    logic [31:0] redirect_pc;
    logic        hold;               // ID: load-use hazard, freeze IF and ID
    logic        advance_if;         // IF/ID move forward this cycle

    assign advance_if = !stall && !hold;

    // ================================================================ IF
    logic [31:0] pc, pc_next;
    logic        pred_taken;
    logic [31:0] pred_target;

    always_comb begin
        if (mispredict)      pc_next = redirect_pc;
        else if (pred_taken) pc_next = pred_target;
        else                 pc_next = pc + 32'd4;
    end

    always_ff @(posedge clk) begin
        if (reset)                         pc <= RESET_PC;
        else if (advance_if)               pc <= pc_next;
    end

    assign icache_addr = pc;
    assign icache_re   = !hold;              // accepted by the cache when !stall

    // What the instruction now being fetched will need in ID. f_kill marks a
    // fetch that turned out to be on the wrong path (or no fetch at all).
    logic [31:0] f_pc, f_pred_target;
    logic        f_pred_taken, f_kill;

    always_ff @(posedge clk) begin
        if (reset) begin
            f_pc          <= '0;
            f_pred_taken  <= 1'b0;
            f_pred_target <= '0;
            f_kill        <= 1'b1;
        end else if (!stall && mispredict) begin
            f_kill        <= 1'b1;               // this cycle's fetch is wrong-path
        end else if (advance_if) begin
            f_pc          <= pc;
            f_pred_taken  <= pred_taken;
            f_pred_target <= pred_target;
            f_kill        <= 1'b0;
        end
    end

    // ================================================================ ID
    logic [31:0] id_inst, id_pc;
    logic        id_valid;
    assign id_inst  = icache_dout;
    assign id_pc    = f_pc;
    assign id_valid = !f_kill;

    logic        id_pc_sel, id_reg_wen, id_a_sel, id_b_sel, id_mem_write, id_mem_read;
    logic        id_csr_we, id_csr_imm;
    imm_sel_e    id_imm_sel;
    alu_op_e     id_alu_op;
    wb_sel_e     id_wb_sel;

    qz_control u_control (
        .inst      (id_inst),
        .pc_sel    (id_pc_sel),
        .reg_wen   (id_reg_wen),
        .a_sel     (id_a_sel),
        .b_sel     (id_b_sel),
        .mem_write (id_mem_write),
        .mem_read  (id_mem_read),
        .csr_we    (id_csr_we),
        .csr_imm   (id_csr_imm),
        .imm_sel   (id_imm_sel),
        .alu_op    (id_alu_op),
        .wb_sel    (id_wb_sel)
    );

    logic [31:0] id_imm;
    qz_imm_gen u_imm_gen (.inst(id_inst), .imm_sel(id_imm_sel), .imm(id_imm));

    logic [4:0]  id_rs1, id_rs2;
    logic [31:0] rf_rdata1, rf_rdata2;
    assign id_rs1 = id_inst[19:15];
    assign id_rs2 = id_inst[24:20];

    // WB stage (declared here for the register file and bypass).
    logic        wb_valid, wb_reg_wen;
    logic [31:0] wb_result, wb_data;
    wb_sel_e     wb_sel;
    logic [4:0]  wb_rd;
    logic [2:0]  wb_funct3;
    logic        wb_writes_rd;
    assign wb_writes_rd = wb_valid && wb_reg_wen && (wb_rd != 5'd0);

    qz_regfile u_regfile (
        .clk    (clk),
        .reset  (reset),
        .wen    (wb_writes_rd && !stall),
        .waddr  (wb_rd),
        .wdata  (wb_data),
        .raddr1 (id_rs1),
        .raddr2 (id_rs2),
        .rdata1 (rf_rdata1),
        .rdata2 (rf_rdata2)
    );

    // The register file is written at the end of WB; bypass that value to an
    // instruction reading the same register in ID.
    logic [31:0] id_rs1_data, id_rs2_data;
    assign id_rs1_data = (wb_writes_rd && wb_rd == id_rs1) ? wb_data : rf_rdata1;
    assign id_rs2_data = (wb_writes_rd && wb_rd == id_rs2) ? wb_data : rf_rdata2;

    // Which source registers the instruction really reads (so LUI, JAL, etc.
    // don't cause false load-use stalls).
    logic [6:0] id_opcode;
    logic       id_uses_rs1, id_uses_rs2;
    assign id_opcode   = id_inst[6:0];
    assign id_uses_rs1 = id_opcode inside {OPC_JALR, OPC_BRANCH, OPC_LOAD, OPC_STORE,
                                           OPC_ARI_ITYPE, OPC_ARI_RTYPE}
                         || (id_opcode == OPC_CSR && !id_csr_imm);
    assign id_uses_rs2 = id_opcode inside {OPC_BRANCH, OPC_STORE, OPC_ARI_RTYPE};

    // ================================================================ EX
    // ID/EX pipeline register.
    logic        ex_valid, ex_pc_sel, ex_reg_wen, ex_a_sel, ex_b_sel;
    logic        ex_mem_write, ex_mem_read, ex_csr_we, ex_csr_imm;
    alu_op_e     ex_alu_op;
    wb_sel_e     ex_wb_sel;
    logic [31:0] ex_inst, ex_pc, ex_imm, ex_rs1_val, ex_rs2_val;
    logic        ex_pred_taken;
    logic [31:0] ex_pred_target;
    logic        ex_uses_rs1, ex_uses_rs2;

    // Load-use: a load in EX whose result the instruction in ID needs.
    logic [4:0] ex_rd;
    assign ex_rd = ex_inst[11:7];
    // hold never coincides with mispredict (that needs a branch/jump in EX,
    // this a load), so it doesn't wait for the branch resolution: that keeps
    // the EX path out of the fetch enables.
    assign hold  = ex_valid && ex_mem_read && (ex_rd != 5'd0) && id_valid &&
                   ((id_uses_rs1 && id_rs1 == ex_rd) || (id_uses_rs2 && id_rs2 == ex_rd));

    always_ff @(posedge clk) begin
        if (reset) begin
            ex_valid <= 1'b0;
        end else if (!stall) begin
            // A bubble on a load-use hold or when ID holds a squashed instruction.
            ex_valid <= id_valid && !hold && !mispredict;
        end
    end

    always_ff @(posedge clk) begin
        if (!stall) begin
            ex_pc_sel      <= id_pc_sel;
            ex_reg_wen     <= id_reg_wen;
            ex_a_sel       <= id_a_sel;
            ex_b_sel       <= id_b_sel;
            ex_mem_write   <= id_mem_write;
            ex_mem_read    <= id_mem_read;
            ex_csr_we      <= id_csr_we;
            ex_csr_imm     <= id_csr_imm;
            ex_alu_op      <= id_alu_op;
            ex_wb_sel      <= id_wb_sel;
            ex_inst        <= id_inst;
            ex_pc          <= id_pc;
            ex_imm         <= id_imm;
            ex_rs1_val     <= id_rs1_data;
            ex_rs2_val     <= id_rs2_data;
            ex_pred_taken  <= f_pred_taken;
            ex_pred_target <= f_pred_target;
            ex_uses_rs1    <= id_uses_rs1;
            ex_uses_rs2    <= id_uses_rs2;
        end
    end

    // MEM stage (declared here for forwarding).
    logic        mem_valid, mem_reg_wen, mem_mem_read;
    logic [31:0] mem_result;
    logic [4:0]  mem_rd;
    logic [2:0]  mem_funct3;
    logic        mem_fwd_ok;
    // A load in MEM has no data yet; the load-use hold guarantees EX never
    // needs it.
    assign mem_fwd_ok = mem_valid && mem_reg_wen && !mem_mem_read && (mem_rd != 5'd0);

    logic [4:0]  ex_rs1, ex_rs2;
    logic [31:0] rs1_data, rs2_data;
    assign ex_rs1 = ex_inst[19:15];
    assign ex_rs2 = ex_inst[24:20];

    always_comb begin
        if (mem_fwd_ok && mem_rd == ex_rs1)        rs1_data = mem_result;
        else if (wb_writes_rd && wb_rd == ex_rs1)  rs1_data = wb_data;
        else                                       rs1_data = ex_rs1_val;
        if (mem_fwd_ok && mem_rd == ex_rs2)        rs2_data = mem_result;
        else if (wb_writes_rd && wb_rd == ex_rs2)  rs2_data = wb_data;
        else                                       rs2_data = ex_rs2_val;
    end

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
        .a   (ex_a_sel ? ex_pc  : rs1_data),
        .b   (ex_b_sel ? ex_imm : rs2_data),
        .op  (ex_alu_op),
        .out (alu_out)
    );

    // Resolve: compare what happened with what was predicted at fetch.
    logic is_cti, actual_taken;
    assign is_cti       = is_branch || ex_pc_sel;
    assign actual_taken = ex_pc_sel || branch_taken;
    assign mispredict   = ex_valid && ((actual_taken != ex_pred_taken) ||
                                       (actual_taken && alu_out != ex_pred_target));
    assign redirect_pc  = actual_taken ? alu_out : ex_pc + 32'd4;

    // Branch target buffer + 2-bit counters: looked up with the fetch PC,
    // trained by every branch and jump as it leaves EX.
    if (BP_ENTRIES > 0) begin : g_bp
        localparam int IDX = $clog2(BP_ENTRIES);
        localparam int TAG = 30 - IDX;

        logic            valid  [BP_ENTRIES];
        logic [TAG-1:0]  tag    [BP_ENTRIES];
        logic [31:2]     target [BP_ENTRIES];
        logic [1:0]      ctr    [BP_ENTRIES];   // >= 2'b10 predicts taken

        logic [IDX-1:0] f_idx, u_idx;
        assign f_idx = pc[2 +: IDX];
        assign u_idx = ex_pc[2 +: IDX];

        logic hit;
        assign hit         = valid[f_idx] && tag[f_idx] == pc[31 -: TAG];
        assign pred_taken  = hit && ctr[f_idx][1];
        assign pred_target = {target[f_idx], 2'b00};

        logic u_hit;
        assign u_hit = valid[u_idx] && tag[u_idx] == ex_pc[31 -: TAG];

        always_ff @(posedge clk) begin
            if (reset) begin
                valid <= '{default: 1'b0};
            end else if (!stall && ex_valid && is_cti) begin
                if (u_hit) begin
                    if (actual_taken) begin
                        target[u_idx] <= alu_out[31:2];
                        if (ctr[u_idx] != 2'b11) ctr[u_idx] <= ctr[u_idx] + 2'd1;
                    end else if (ctr[u_idx] != 2'b00) begin
                        ctr[u_idx] <= ctr[u_idx] - 2'd1;
                    end
                end else if (actual_taken) begin     // allocate on taken
                    valid[u_idx]  <= 1'b1;
                    tag[u_idx]    <= ex_pc[31 -: TAG];
                    target[u_idx] <= alu_out[31:2];
                    ctr[u_idx]    <= 2'b10;
                end
            end
        end
    end else begin : g_no_bp
        assign pred_taken  = 1'b0;
        assign pred_target = '0;
    end

    // Result for MEM/WB (and forwarding): jumps write PC + 4.
    logic [31:0] ex_result;
    assign ex_result = (ex_wb_sel == WB_PC4) ? ex_pc + 32'd4 : alu_out;

    // Store data and byte mask, registered into MEM.
    logic [3:0]  ex_store_mask;
    logic [31:0] ex_store_data;
    qz_store_align u_store_align (
        .funct3   (funct3),
        .addr_low (alu_out[1:0]),
        .data     (rs2_data),
        .mask     (ex_store_mask),
        .wdata    (ex_store_data)
    );

    // Data-cache request from EX (accepted by the cache when !stall).
    assign dcache_addr    = {alu_out[31:2], 2'b00};
    assign dcache_din     = ex_store_data;
    assign dcache_pending = ex_valid && (ex_mem_read || ex_mem_write);
    assign dcache_re      = ex_valid && ex_mem_read;
    assign dcache_we      = (ex_valid && ex_mem_write) ? ex_store_mask : 4'b0000;

    // CSR: only writes to tohost are implemented.
    logic        ex_tohost;
    logic [31:0] ex_csr_wdata;
    assign ex_tohost    = ex_csr_we && ex_inst[31:20] == CSR_TOHOST;
    assign ex_csr_wdata = ex_csr_imm ? {27'b0, ex_rs1} : rs1_data;

    // ================================================================ MEM
    logic [31:0] mem_csr_wdata;
    wb_sel_e     mem_wb_sel;
    logic        mem_tohost;

    always_ff @(posedge clk) begin
        if (reset) begin
            mem_valid <= 1'b0;
        end else if (!stall) begin
            mem_valid <= ex_valid;
        end
    end

    always_ff @(posedge clk) begin
        if (!stall) begin
            mem_rd         <= ex_rd;
            mem_funct3     <= funct3;
            mem_result     <= ex_result;
            mem_reg_wen    <= ex_reg_wen;
            mem_mem_read   <= ex_mem_read;
            mem_wb_sel     <= ex_wb_sel;
            mem_tohost     <= ex_tohost;
            mem_csr_wdata  <= ex_csr_wdata;
        end
    end


    // ================================================================ WB
    logic        wb_tohost;
    logic [31:0] wb_csr_wdata, wb_mem_word;

    always_ff @(posedge clk) begin
        if (reset) begin
            wb_valid <= 1'b0;
        end else if (!stall) begin
            wb_valid <= mem_valid;
        end
    end

    always_ff @(posedge clk) begin
        if (!stall) begin
            wb_rd        <= mem_rd;
            wb_funct3    <= mem_funct3;
            wb_result    <= mem_result;
            wb_reg_wen   <= mem_reg_wen;
            wb_sel       <= mem_wb_sel;
            wb_tohost    <= mem_tohost;
            wb_csr_wdata <= mem_csr_wdata;
            wb_mem_word  <= dcache_dout;     // load data, valid during MEM
        end
    end

    logic [31:0] load_data;
    qz_load_ext u_load_ext (
        .word     (wb_mem_word),
        .addr_low (wb_result[1:0]),
        .funct3   (wb_funct3),
        .out      (load_data)
    );

    assign wb_data = (wb_sel == WB_MEM) ? load_data : wb_result;

    // tohost is reported from WB, after every older instruction has finished.
    assign csr = (wb_valid && wb_tohost) ? wb_csr_wdata : 32'b0;

    // ================================================================ checks
`ifndef SYNTHESIS
    store_mask_ok: assert property (@(posedge clk) disable iff (reset)
        (|dcache_we) |-> (funct3 == FNC_SW ? dcache_we == 4'b1111 :
                          funct3 == FNC_SH ? dcache_we inside {4'b0011, 4'b1100} :
                                             $onehot(dcache_we)))
        else $error("bad store mask %b for funct3 %0d", dcache_we, funct3);

    lb_sign_ext_ok: assert property (@(posedge clk) disable iff (reset)
        (wb_valid && wb_sel == WB_MEM && wb_funct3 == FNC_LB) |-> (wb_data[31] == wb_data[7]))
        else $error("lb not sign-extended: wb_data = 0x%h", wb_data);

    lh_sign_ext_ok: assert property (@(posedge clk) disable iff (reset)
        (wb_valid && wb_sel == WB_MEM && wb_funct3 == FNC_LH) |-> (wb_data[31] == wb_data[15]))
        else $error("lh not sign-extended: wb_data = 0x%h", wb_data);

    hold_not_with_mispredict: assert property (@(posedge clk) disable iff (reset)
        !(hold && mispredict))
        else $error("load-use hold and misprediction in the same cycle");

    // EX must never need a load that is still in MEM (the hold prevents it).
    no_load_in_mem_fwd: assert property (@(posedge clk) disable iff (reset)
        (ex_valid && mem_valid && mem_mem_read && mem_rd != 5'd0) |->
        !((ex_uses_rs1 && mem_rd == ex_rs1) || (ex_uses_rs2 && mem_rd == ex_rs2)))
        else $error("load-use hazard reached EX: rd x%0d", mem_rd);
`endif

endmodule
