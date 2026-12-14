// riscv-tests environment for Quetzal.
//
// Replaces riscv-tests/env/p/riscv_test.h. The stock "p" environment reports
// pass/fail with ecall and trap handlers, so the core would need CSRs and
// exceptions first. This one writes the result straight to the TOHOST
// register (see sw/common/quetzal.h), so plain RV32I is enough.
#ifndef _ENV_QUETZAL_H
#define _ENV_QUETZAL_H

#define QZ_TOHOST_ADDR 0x10000000

#define RVTEST_RV32U .macro init; .endm
#define RVTEST_RV64U .macro init; .endm
#define TESTNUM gp

#define RVTEST_CODE_BEGIN                                               \
        .section .text.init;                                            \
        .align  6;                                                      \
        .globl _start;                                                  \
_start:                                                                 \
        li x1, 0;  li x2, 0;  li x3, 0;  li x4, 0;                      \
        li x5, 0;  li x6, 0;  li x7, 0;  li x8, 0;                      \
        li x9, 0;  li x10, 0; li x11, 0; li x12, 0;                     \
        li x13, 0; li x14, 0; li x15, 0; li x16, 0;                     \
        li x17, 0; li x18, 0; li x19, 0; li x20, 0;                     \
        li x21, 0; li x22, 0; li x23, 0; li x24, 0;                     \
        li x25, 0; li x26, 0; li x27, 0; li x28, 0;                     \
        li x29, 0; li x30, 0; li x31, 0;                                \
        init;

#define RVTEST_CODE_END                                                 \
1:      j 1b;

#define RVTEST_PASS                                                     \
        fence;                                                          \
        li TESTNUM, 1;                                                  \
        li t0, QZ_TOHOST_ADDR;                                          \
        sw TESTNUM, 0(t0);                                              \
1:      j 1b;

#define RVTEST_FAIL                                                     \
        fence;                                                          \
1:      beqz TESTNUM, 1b;                                               \
        sll TESTNUM, TESTNUM, 1;                                        \
        or TESTNUM, TESTNUM, 1;                                         \
        li t0, QZ_TOHOST_ADDR;                                          \
        sw TESTNUM, 0(t0);                                              \
1:      j 1b;

#define EXTRA_DATA

#define RVTEST_DATA_BEGIN                                               \
        EXTRA_DATA                                                      \
        .data;                                                          \
        .align 4; .global begin_signature; begin_signature:

#define RVTEST_DATA_END .align 4; .global end_signature; end_signature:

#endif
