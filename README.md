# Quetzal

An RV32I core, with Verilator simulation, the riscv-tests ISA suite, Dhrystone,
CoreMark, and Yosys synthesis to SkyWater sky130.

## Setup

Everything except Verilator (installed with Homebrew) lives in this repo:

| What | Where |
|---|---|
| RISC-V GCC 15.2 + newlib (xPack `riscv-none-elf-`) | `tools/` |
| Python venv: `ciel` (PDK manager), `yowasp-yosys` (Yosys 0.71 + slang) | `.venv/` |
| sky130 PDK (`sky130A`, `sky130B`) | `pdk/` |
| riscv-tests (includes Dhrystone), CoreMark | `sw/riscv-tests`, `sw/coremark` (submodules) |
| Sram22 SRAM macros | `ip/sram22_sky130_macros` (shallow submodule) |

The Makefile finds these on its own. `source .venv/bin/activate` also puts the
toolchain on your `PATH` and sets `PDK_ROOT`, `PDK` and `STD_CELL_LIBRARY`.

On a fresh clone: `git submodule update --init --recursive`.

## Usage

```
make sim                    # build the Verilator model, run sw/programs/hello
make sim PROG=rv32ui-p-add  # one ISA test (add WAVES=1 for build/sim/<PROG>.fst)
make test                   # all rv32ui tests, with a pass/fail summary
make bench                  # Dhrystone + CoreMark
make lint                   # verilator --lint-only -Wall
make syn                    # Yosys -> sky130_fd_sc_hd, area report + netlist
make activity               # CoreMark with SAIF tracing: measured toggle rates
make sta                    # OpenSTA on that netlist: slack, Fmax, power/energy
make help                   # everything else
```

Add RTL files to `rtl/filelist.f`. Add your own programs as
`sw/programs/<name>/*.c` and run them with `make sim PROG=<name>`.

## Design

`qz_top` (`rtl/core/qz_top.sv`) is the SoC the testbench drives:

```
             +-- u_icache --+
  u_core ----+              +-- u_arbiter <--> main memory (128-bit, 4-beat bursts)
             +-- u_dcache --+
             +-- mmio_* port (0x1xxx_xxxx: TOHOST, console, cycle counter; uncached)
```

| File | What |
|---|---|
| `qz_pkg.sv` | Opcodes, funct3 codes, ALU ops, memory bus widths |
| `qz_core.sv` | 5-stage pipeline (IF, ID, EX, MEM, WB): forwarding MEM/WB -> EX, one-cycle load-use stall, branches resolved in EX with a BTB, stalls on cache misses |
| `qz_control.sv` | Instruction decoder and ALU-op decoder |
| `qz_imm_gen.sv`, `qz_alu.sv`, `qz_regfile.sv` | Immediates, ALU, 32 x 32 register file |
| `qz_store_align.sv`, `qz_load_ext.sv` | Sub-word store placement and load extension |
| `qz_cache.sv` | Direct-mapped, 4 KiB, 64-byte lines, write-through / no-write-allocate (Sram22 macros) |
| `qz_arbiter.sv` | Shares main memory between the caches (icache first) |

The testbench's main memory, `tb/tb_ext_mem.sv`, implements the EECS 151
`ExtMemModel` protocol cycle for cycle.

## SRAM macros

SRAMs come from [Sram22](https://github.com/ucb-substrate/sram22_sky130_macros),
a shallow submodule in `ip/sram22_sky130_macros`. To use one:

1. Add its name (a directory in `ip/sram22_sky130_macros/`) to `rtl/macros.f`.
2. Instantiate it by that name in your RTL. For example, in a cache:

   ```systemverilog
   sram22_256x32m4w8 data_array (   // 256 x 32 bit = 1 KB, byte write mask
       .clk   (clk),
       .rstb  (rst_n),
       .ce    (data_en),            // access this cycle
       .we    (data_we),            // 1 = write, 0 = read
       .wmask (data_wmask),
       .addr  (data_addr),          // 8 bits
       .din   (data_wdata),
       .dout  (data_rdata)          // valid the cycle after a read; holds until the next read
   );
   ```

`make sim` compiles the macro's Verilog model. `make syn` doesn't synthesize
it: it reads `<name>_<CORNER>.lib`, so the macro stays a single black-box
cell, and the area report counts it. Sram22 provides `tt_025C_1v80`,
`ss_100C_1v60` and `ff_n40C_1v95`, matching the `CORNER=` names.

## Memory map (`sw/common/quetzal.h`)

| Address | Use |
|---|---|
| `0x8000_0000` | 1 MiB RAM, the program is loaded here and execution starts here |
| `0x1000_0000` | TOHOST: write 1 = pass, `(n << 1) \| 1` = fail (test n / exit code n) |
| `0x1000_0004` | CONSOLE: the low byte is printed by the simulator |
| `0x1000_0008` / `0x1000_000C` | cycle counter, low / high word (read) |

The ISA tests use `sw/env/riscv_test.h` in place of the stock riscv-tests
environment. It reports results by storing to TOHOST, so the core needs no
CSRs, traps or `ecall`. `fence_i` and `ma_data` are left out by default
(Zifencei and misaligned access are beyond base RV32I).

## Benchmarks

Timing uses the cycle counter, with a nominal 1 MHz clock:

- **Dhrystone**: DMIPS/MHz = "Dhrystones per Second" / 1757.
- **CoreMark**: "Iterations/Sec" is CoreMark/MHz. Correct results for the
  default 10 iterations give `crcfinal 0xfcaf`. Simulation can't reach
  CoreMark's 10-second minimum run time, so "Errors detected" always appears
  and is expected. Change the iteration count with `COREMARK_ITERS=<n>`.

## CI

Two GitHub Actions workflows share their tool setup
(`.github/actions/setup-tools`):

- **CI** (`.github/workflows/main.yml`) runs on every push to `main` and every
  pull request: `make lint`, `make build-sim`, `make test`. Any failure fails
  the run.
- **Performance** (`.github/workflows/perf.yml`) runs only when started by
  hand: Actions tab, "Performance", "Run workflow", then pick a branch. It runs
  `make bench`, `make activity`, `make syn` and `make sta`, then
  `make report`, and shows
  DMIPS/MHz, CoreMark/MHz, area, cells and flip-flops, timing (worst setup and
  hold slack, critical path, Fmax) and power and energy (total power split
  into internal/switching/leakage, energy per cycle, per instruction, per
  CoreMark iteration and per Dhrystone run) on the run's Summary page, with
  the change from the last successful Performance run on `main`. You can set
  the CoreMark iterations, clock period and corner when starting it. It fails
  only if a benchmark, synthesis, STA or the activity run breaks, not if the
  numbers get worse (negative slack included).
  Power comes from real switching activity: `make activity` runs CoreMark on
  a Verilator model built with `--trace-saif`, and `make sta` gives each
  netlist cell that drives a named RTL signal (over 99% of the flip-flops,
  plus the SRAM controls) its measured toggle rate, so power and energy
  follow what the RTL actually does. Synthesis buffers high-fanout nets
  (max fanout about 30, as a layout tool would), reset is left out of timing,
  and Fmax comes from internal paths only, with I/O paths reported apart.
  Runs are compared with `main` only when their clock, corner, CoreMark
  iterations and activity source match. Timing uses an ideal clock and no
  wires, and power leaves out clock-tree and wire power, so treat both as
  estimates for comparing commits. `make sta` needs OpenSTA; CI builds it
  with `.github/scripts/build-opensta.sh`.

Run `make report` locally after the other targets for the same table.
