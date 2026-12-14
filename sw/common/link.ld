/* Linker script for the Quetzal simulation platform (1 MiB RAM at 0x80000000). */
OUTPUT_ARCH("riscv")
ENTRY(_start)

MEMORY
{
  RAM (rwx) : ORIGIN = 0x80000000, LENGTH = 1M
}

STACK_SIZE = 64K;

SECTIONS
{
  .text : {
    *(.text.init)
    *(.text .text.*)
  } > RAM

  .rodata : ALIGN(4) {
    *(.rodata .rodata.*)
    *(.srodata .srodata.*)
    PROVIDE(__init_array_start = .);
    KEEP(*(.init_array .init_array.*))
    PROVIDE(__init_array_end = .);
    PROVIDE(__fini_array_start = .);
    KEEP(*(.fini_array .fini_array.*))
    PROVIDE(__fini_array_end = .);
  } > RAM

  .data : ALIGN(4) {
    *(.data .data.*)
    __global_pointer$ = . + 0x800;
    *(.sdata .sdata.*)
    . = ALIGN(4);
  } > RAM

  .bss (NOLOAD) : ALIGN(4) {
    __bss_start = .;
    *(.sbss .sbss.*)
    *(.bss .bss.*)
    *(COMMON)
    . = ALIGN(4);
    __bss_end = .;
  } > RAM

  _end = .;
  PROVIDE(end = .);
  __stack_top   = ORIGIN(RAM) + LENGTH(RAM);
  __heap_limit  = __stack_top - STACK_SIZE;

  /DISCARD/ : { *(.comment) *(.riscv.attributes) }
}
