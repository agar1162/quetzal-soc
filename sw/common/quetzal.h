// Quetzal simulation platform: memory map shared by software and tb/tb_top.sv.
//
//   0x8000_0000 - 0x800F_FFFF  RAM (1 MiB), program loaded at 0x8000_0000
//   0x1000_0000  TOHOST   (W)  end simulation: 1 = pass, (code << 1) | 1 = fail
//   0x1000_0004  CONSOLE  (W)  low byte is printed to the simulator's stdout
//   0x1000_0008  CYCLE_LO (R)  cycle counter, low 32 bits
//   0x1000_000C  CYCLE_HI (R)  cycle counter, high 32 bits
#ifndef QUETZAL_H
#define QUETZAL_H

#include <stdint.h>

#define QZ_TOHOST   (*(volatile uint32_t *)0x10000000u)
#define QZ_CONSOLE  (*(volatile uint32_t *)0x10000004u)
#define QZ_CYCLE_LO (*(volatile uint32_t *)0x10000008u)
#define QZ_CYCLE_HI (*(volatile uint32_t *)0x1000000Cu)

static inline uint32_t qz_cycles32(void) { return QZ_CYCLE_LO; }

static inline uint64_t qz_cycles64(void) {
  uint32_t hi, lo;
  do {
    hi = QZ_CYCLE_HI;
    lo = QZ_CYCLE_LO;
  } while (hi != QZ_CYCLE_HI);
  return ((uint64_t)hi << 32) | lo;
}

#endif
