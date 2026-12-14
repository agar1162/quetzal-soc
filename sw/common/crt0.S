# Startup code for C programs: set up gp/sp, clear .bss, run main, exit.
    .section .text.init
    .globl _start
_start:
    .option push
    .option norelax
    la      gp, __global_pointer$
    .option pop
    la      sp, __stack_top

    la      t0, __bss_start
    la      t1, __bss_end
1:  bgeu    t0, t1, 2f
    sw      zero, 0(t0)
    addi    t0, t0, 4
    j       1b
2:
    li      a0, 0           # argc
    li      a1, 0           # argv
    call    main
    call    exit            # flushes stdio, then calls _exit(a0)
3:  j       3b
