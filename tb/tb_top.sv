// Quetzal simulation testbench: clock/reset, 1 MiB RAM, MMIO, and pass/fail.
// The memory map is documented in sw/common/quetzal.h.
//
// Core interface expected by this testbench:
//   * Instruction port: core drives imem_addr; imem_rdata returns the word at
//     that address in the same cycle (combinational read).
//   * Data port: loads are combinational like the instruction port; stores
//     commit on the rising clock edge when dmem_we is high, writing the bytes
//     enabled in dmem_wstrb.
//   * Addresses are byte addresses; memory ignores addr[1:0] and returns the
//     whole aligned word, so the core shifts/extends sub-word loads and places
//     sub-word store data and strobes itself.
//   * rst_n is active-low; the core starts fetching at RESET_PC once it rises.
//
// Plusargs:
//   +hex=<file>        program image ($readmemh, one 32-bit word per line)
//   +max_cycles=<n>    give up after n cycles (default 10,000,000)
//   +trace=<file.fst>  dump waveforms
`timescale 1ns/1ps

module tb_top;

    localparam logic [31:0] MEM_BASE     = 32'h8000_0000;
    localparam int unsigned MEM_WORDS    = (1 << 20) / 4;   // 1 MiB
    localparam logic [31:0] MMIO_TOHOST  = 32'h1000_0000;
    localparam logic [31:0] MMIO_CONSOLE = 32'h1000_0004;
    localparam logic [31:0] MMIO_CYC_LO  = 32'h1000_0008;
    localparam logic [31:0] MMIO_CYC_HI  = 32'h1000_000C;

    // ------------------------------------------------------------ clock/reset
    logic clk;
    logic rst_n;
    initial clk = 1'b0;
    always #5 clk = ~clk;   // 100 MHz nominal

    // ------------------------------------------------------------ DUT
    logic [31:0] imem_addr, imem_rdata;
    logic [31:0] dmem_addr, dmem_wdata, dmem_rdata;
    logic        dmem_re, dmem_we;
    logic [3:0]  dmem_wstrb;

    quetzal_core #(.RESET_PC(MEM_BASE)) dut (
        .clk        (clk),
        .rst_n      (rst_n),
        .imem_addr  (imem_addr),
        .imem_rdata (imem_rdata),
        .dmem_addr  (dmem_addr),
        .dmem_re    (dmem_re),
        .dmem_we    (dmem_we),
        .dmem_wstrb (dmem_wstrb),
        .dmem_wdata (dmem_wdata),
        .dmem_rdata (dmem_rdata)
    );

    // ------------------------------------------------------------ memory
    logic [31:0] mem [MEM_WORDS];
    logic [63:0] cycle;

    function automatic logic in_ram(logic [31:0] addr);
        return (addr - MEM_BASE) < (MEM_WORDS * 4);
    endfunction

    /* verilator lint_off UNUSEDSIGNAL */
    function automatic logic [17:0] word_idx(logic [31:0] addr);
        logic [31:0] off;
        off = addr - MEM_BASE;
        return off[19:2];
    endfunction
    /* verilator lint_on UNUSEDSIGNAL */

    assign imem_rdata = in_ram(imem_addr) ? mem[word_idx(imem_addr)] : 32'h0000_0000;

    always_comb begin
        dmem_rdata = 32'h0;
        if (in_ram(dmem_addr))             dmem_rdata = mem[word_idx(dmem_addr)];
        else if (dmem_addr == MMIO_CYC_LO) dmem_rdata = cycle[31:0];
        else if (dmem_addr == MMIO_CYC_HI) dmem_rdata = cycle[63:32];
    end

    // dmem_re is part of the interface (useful for read side effects later)
    // but this memory model doesn't need it.
    logic unused_re;
    assign unused_re = dmem_re;

    // ------------------------------------------------------------ run control
    string       hex_file, trace_file;
    logic [63:0] max_cycles;

    initial begin
        rst_n = 1'b0;
        foreach (mem[i]) mem[i] = 32'h0;
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("[tb] ERROR: no program given, run with +hex=<file>");
            $fatal(1, "simulation failed");
        end
        $readmemh(hex_file, mem);
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd10_000_000;
        if ($value$plusargs("trace=%s", trace_file)) begin
            $dumpfile(trace_file);
            $dumpvars(0, tb_top);
            $display("[tb] waveform: %s", trace_file);
        end
        $display("[tb] program: %s", hex_file);
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cycle <= '0;
        end else begin
            cycle <= cycle + 64'd1;

            if (dmem_we) begin
                if (in_ram(dmem_addr)) begin
                    for (int b = 0; b < 4; b++)
                        if (dmem_wstrb[b]) mem[word_idx(dmem_addr)][8*b +: 8] <= dmem_wdata[8*b +: 8];
                end else if (dmem_addr == MMIO_CONSOLE) begin
                    $write("%c", dmem_wdata[7:0]);
                    $fflush();
                end else if (dmem_addr == MMIO_TOHOST) begin
                    if (dmem_wdata == 32'd1) begin
                        $display("[tb] PASS after %0d cycles", cycle + 64'd1);
                        $finish;
                    end else begin
                        $display("[tb] FAIL: test/exit code %0d after %0d cycles",
                                 dmem_wdata >> 1, cycle + 64'd1);
                        $fatal(1, "simulation failed");
                    end
                end else begin
                    $display("[tb] WARNING: store to unmapped address 0x%08h (cycle %0d)",
                             dmem_addr, cycle);
                end
            end

            if (cycle >= max_cycles) begin
                $display("[tb] TIMEOUT after %0d cycles (imem_addr = 0x%08h)", cycle, imem_addr);
                $fatal(1, "simulation failed");
            end
        end
    end

endmodule
