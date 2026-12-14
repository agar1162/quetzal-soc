// Stand-in for riscv-tests/benchmarks/common/util.h, used when building
// Dhrystone for Quetzal. The original reads CSRs (mcycle); this version
// reads the platform's memory-mapped cycle counter so the core needs no CSRs.
#ifndef QZ_UTIL_H
#define QZ_UTIL_H

#include "quetzal.h"

#define read_csr(reg) qz_cycles32()

static inline void setStats(int enable) { (void)enable; }

#endif
