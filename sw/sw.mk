# Software build rules: included by the top-level Makefile.
# Every program ends up as $(SW_BUILD)/<name>.{elf,hex,dump}.

SW_DIR      := $(ROOT)/sw
SW_BUILD    := $(BUILD)/sw
RISCV_TESTS := $(SW_DIR)/riscv-tests
COREMARK    := $(SW_DIR)/coremark

RISCV_PREFIX ?= riscv-none-elf-
# Use the repo's toolchain if it's there, otherwise whatever is on PATH.
RISCV_BIN ?= $(if $(wildcard $(TOOLCHAIN_BIN)/$(RISCV_PREFIX)gcc),$(TOOLCHAIN_BIN)/)
CC      := $(RISCV_BIN)$(RISCV_PREFIX)gcc
OBJCOPY := $(RISCV_BIN)$(RISCV_PREFIX)objcopy
OBJDUMP := $(RISCV_BIN)$(RISCV_PREFIX)objdump
PYTHON  ?= python3

MARCH ?= rv32i
MABI  ?= ilp32

ARCH_FLAGS := -march=$(MARCH) -mabi=$(MABI)
LDSCRIPT   := $(SW_DIR)/common/link.ld
LDFLAGS    := -T $(LDSCRIPT) -nostartfiles -static -Wl,--gc-sections -Wl,--no-warn-rwx-segments \
              -u _printf_float   # newlib-nano: enable %f in printf

# riscv-tests ISA tests (plain assembly, no libc)
ISA_CFLAGS := $(ARCH_FLAGS) -nostdlib -static \
              -I$(SW_DIR)/env -I$(RISCV_TESTS)/isa/macros/scalar

# C programs (newlib-nano, platform startup code)
C_OPT    ?= -O2
CFLAGS   := $(ARCH_FLAGS) $(C_OPT) -g -ffunction-sections -fdata-sections \
            -specs=nano.specs -I$(SW_DIR)/common
CRT_SRCS := $(SW_DIR)/common/crt0.S $(SW_DIR)/common/syscalls.c

# --- ISA tests -------------------------------------------------------------
# fence_i (Zifencei) and ma_data (misaligned accesses) need features beyond
# base RV32I, so they are left out by default. Add them back with
# `make test ISA_TESTS="... fence_i ma_data"`.
ISA_TESTS ?= simple add addi and andi auipc beq bge bgeu blt bltu bne \
             fence jal jalr lb lbu lh lhu lw ld_st lui or ori \
             sb sh sw st_ld sll slli slt slti sltiu sltu sra srai srl srli \
             sub xor xori
ISA_PROGS := $(addprefix rv32ui-p-,$(ISA_TESTS))

$(SW_BUILD)/rv32ui-p-%.elf: $(RISCV_TESTS)/isa/rv32ui/%.S $(SW_DIR)/env/riscv_test.h $(LDSCRIPT) $(SW_DIR)/sw.mk
	@mkdir -p $(@D)
	$(CC) $(ISA_CFLAGS) -T $(LDSCRIPT) -Wl,--no-warn-rwx-segments $< -o $@

# --- Dhrystone (from riscv-tests/benchmarks) -------------------------------
DHRY_DIR   := $(RISCV_TESTS)/benchmarks/dhrystone
DHRY_RUNS  ?= 500
DHRY_FLAGS := -std=gnu99 -fno-inline -DNUMBER_OF_RUNS=$(DHRY_RUNS) \
              -Wno-implicit-int -Wno-implicit-function-declaration \
              -Wno-return-type -Wno-old-style-definition

$(SW_BUILD)/dhrystone.elf: $(wildcard $(DHRY_DIR)/*.c $(DHRY_DIR)/*.h) $(CRT_SRCS) $(SW_DIR)/common/util.h $(LDSCRIPT) $(SW_DIR)/sw.mk
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(DHRY_FLAGS) $(wildcard $(DHRY_DIR)/*.c) $(CRT_SRCS) $(LDFLAGS) -o $@

# --- CoreMark --------------------------------------------------------------
# CoreMark insists on >= 10 s of run time; ticks are cycles at a nominal
# 1 MHz, so that means >= 10 M cycles. 20 iterations keeps a margin down to a
# CPI of about 0.6. Iterations/Sec in the output is CoreMark/MHz. CoreMark
# checks its list/matrix/state CRCs itself for any iteration count.
COREMARK_ITERS ?= 20
COREMARK_SRCS  := $(addprefix $(COREMARK)/,core_list_join.c core_main.c core_matrix.c core_state.c core_util.c) \
                  $(SW_DIR)/coremark_port/core_portme.c

$(SW_BUILD)/coremark.elf: $(COREMARK_SRCS) $(wildcard $(COREMARK)/*.h $(SW_DIR)/coremark_port/*.h) $(CRT_SRCS) $(LDSCRIPT) $(SW_DIR)/sw.mk
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) -I$(SW_DIR)/coremark_port -I$(COREMARK) \
	  -DPERFORMANCE_RUN=1 -DITERATIONS=$(COREMARK_ITERS) \
	  $(COREMARK_SRCS) $(CRT_SRCS) $(LDFLAGS) -o $@

# --- Your own programs: sw/programs/<name>/*.c|*.S -------------------------
USER_PROGS := $(notdir $(patsubst %/,%,$(wildcard $(SW_DIR)/programs/*/)))

.SECONDEXPANSION:
$(addprefix $(SW_BUILD)/,$(addsuffix .elf,$(USER_PROGS))): $(SW_BUILD)/%.elf: \
    $$(wildcard $(SW_DIR)/programs/$$*/*.c $(SW_DIR)/programs/$$*/*.S $(SW_DIR)/programs/$$*/*.h) $(CRT_SRCS) $(LDSCRIPT) $(SW_DIR)/sw.mk
	@mkdir -p $(@D)
	$(CC) $(CFLAGS) $(filter %.c %.S,$^) $(LDFLAGS) -o $@

# --- ELF -> hex / disassembly ----------------------------------------------
$(SW_BUILD)/%.bin: $(SW_BUILD)/%.elf
	$(OBJCOPY) -O binary $< $@

$(SW_BUILD)/%.hex: $(SW_BUILD)/%.bin $(SW_DIR)/scripts/bin2hex.py
	$(PYTHON) -I $(SW_DIR)/scripts/bin2hex.py $< $@

$(SW_BUILD)/%.dump: $(SW_BUILD)/%.elf
	$(OBJDUMP) -d $< > $@

.PRECIOUS: $(SW_BUILD)/%.elf $(SW_BUILD)/%.bin $(SW_BUILD)/%.hex $(SW_BUILD)/%.dump

ALL_PROGS := $(ISA_PROGS) dhrystone coremark $(USER_PROGS)
