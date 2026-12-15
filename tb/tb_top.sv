// Quetzal simulation testbench: clock/reset, 1 MiB RAM, MMIO, and pass/fail.
// The memory map is documented in sw/common/quetzal.h.
//
// DUT: qz_top (core + caches). Main memory is tb_ext_mem, which speaks the
// 151 ExtMemModel protocol; the program image is loaded into it. MMIO
// (TOHOST, console, cycle counter) arrives on qz_top's uncached mmio_* port.
// rst_n is active-low; the core starts fetching at RESET_PC once it rises.
//
// Plusargs:
//   +hex=<file>        program image ($readmemh, one 32-bit word per line)
//   +max_cycles=<n>    give up after n cycles (default 100,000,000)
//   +trace=<file.fst>  dump waveforms
`timescale 1ns/1ps

module tb_top #(
    parameter int BP_ENTRIES = 16    // override with make ... BP_ENTRIES=<n>
);
    import qz_pkg::*;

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
    logic                          mem_req_valid, mem_req_ready, mem_req_rw;
    logic [MEM_ADDR_BITS-1:0]     mem_req_addr;
    logic [MEM_TAG_BITS-1:0]      mem_req_tag, mem_resp_tag;
    logic                          mem_req_data_valid, mem_req_data_ready;
    logic [MEM_DATA_BITS-1:0]     mem_req_data_bits, mem_resp_data;
    logic [(MEM_DATA_BITS/8)-1:0] mem_req_data_mask;
    logic                          mem_resp_valid;
    logic [31:0]                   mmio_addr, mmio_wdata, mmio_rdata, csr;
    logic                          mmio_re, mmio_we;
    logic [3:0]                    mmio_wstrb;

    qz_top #(.RESET_PC(MEM_BASE), .BP_ENTRIES(BP_ENTRIES)) u_dut (
        .clk, .rst_n,
        .mem_req_valid, .mem_req_ready, .mem_req_rw, .mem_req_addr, .mem_req_tag,
        .mem_req_data_valid, .mem_req_data_ready, .mem_req_data_bits, .mem_req_data_mask,
        .mem_resp_valid, .mem_resp_tag, .mem_resp_data,
        .mmio_addr, .mmio_re, .mmio_we, .mmio_wstrb, .mmio_wdata, .mmio_rdata,
        .csr
    );

    // ------------------------------------------------------------ memory
    tb_ext_mem #(.MEM_BASE(MEM_BASE), .MEM_WORDS(MEM_WORDS)) u_mem (
        .clk, .rst_n,
        .mem_req_valid, .mem_req_ready, .mem_req_rw, .mem_req_addr, .mem_req_tag,
        .mem_req_data_valid, .mem_req_data_ready, .mem_req_data_bits, .mem_req_data_mask,
        .mem_resp_valid, .mem_resp_data, .mem_resp_tag
    );

    logic [63:0] cycle;

    always_comb begin
        mmio_rdata = 32'h0;
        if      (mmio_addr == MMIO_CYC_LO) mmio_rdata = cycle[31:0];
        else if (mmio_addr == MMIO_CYC_HI) mmio_rdata = cycle[63:32];
    end

    // mmio_re is part of the interface (for read side effects later) but
    // nothing here needs it.
    logic unused_re;
    assign unused_re = mmio_re;

    // ------------------------------------------------------------ run control
    // Performance counters, from the core's EX stage (an instruction leaves
    // EX in every cycle the pipeline is not stalled).
    longint instret, ctis, taken, mispredicts;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            instret <= 0; ctis <= 0; taken <= 0; mispredicts <= 0;
        end else if (!u_dut.stall) begin
            if (u_dut.u_core.ex_valid)     instret     <= instret + 1;
            if (u_dut.u_core.ex_valid && u_dut.u_core.is_cti) begin
                ctis  <= ctis + 1;
                if (u_dut.u_core.actual_taken) taken <= taken + 1;
            end
            if (u_dut.u_core.mispredict)   mispredicts <= mispredicts + 1;
        end
    end

    function automatic void print_stats();
        $display("[tb] stats: instret %0d  CPI %.3f  branches+jumps %0d (taken %0d)  mispredicts %0d  (BP_ENTRIES=%0d)",
                 instret, real'(cycle + 1) / real'(instret > 0 ? instret : 1), ctis, taken, mispredicts, BP_ENTRIES);
    endfunction

    task automatic finish_tohost(logic [31:0] value);
        print_stats();
        if (value == 32'd1) begin
            $display("[tb] PASS after %0d cycles", cycle + 64'd1);
            $finish;
        end else begin
            $display("[tb] FAIL: test/exit code %0d after %0d cycles", value >> 1, cycle + 64'd1);
            $fatal(1, "simulation failed");
        end
    endtask

    string       hex_file, trace_file;
    logic [63:0] max_cycles;

    initial begin
        rst_n = 1'b0;
        foreach (u_mem.mem[i]) u_mem.mem[i] = 32'h0;
        if (!$value$plusargs("hex=%s", hex_file)) begin
            $display("[tb] ERROR: no program given, run with +hex=<file>");
            $fatal(1, "simulation failed");
        end
        $readmemh(hex_file, u_mem.mem);
        if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 64'd100_000_000;
        if ($value$plusargs("trace=%s", trace_file)) begin
            $dumpfile(trace_file);
            $dumpvars(0, tb_top);
            $display("[tb] waveform: %s", trace_file);
        end
        $display("[tb] program: %s", hex_file);
        // Release reset on a falling edge so no flop sees it change at the
        // same instant as its clock edge.
        repeat (5) @(posedge clk);
        @(negedge clk) rst_n = 1'b1;
    end

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cycle <= '0;
        end else begin
            cycle <= cycle + 64'd1;

            if (mmio_we) begin
                if (mmio_addr == MMIO_CONSOLE) begin
                    $write("%c", mmio_wdata[7:0]);
                    $fflush();
                end else if (mmio_addr == MMIO_TOHOST) begin
                    finish_tohost(mmio_wdata);
                end else begin
                    $display("[tb] WARNING: store to unmapped address 0x%08h (cycle %0d)",
                             mmio_addr, cycle);
                end
            end

            // The 151 test environment reports through csrw tohost instead.
            if (csr != 32'd0) finish_tohost(csr);

            if (cycle >= max_cycles) begin
                $display("[tb] TIMEOUT after %0d cycles (pc = 0x%08h)", cycle, u_dut.icache_addr);
                $fatal(1, "simulation failed");
            end
        end
    end

endmodule
