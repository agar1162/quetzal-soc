// Smoke test: `make sim PROG=hello`. Add your own programs as
// sw/programs/<name>/*.c and run them with `make sim PROG=<name>`.
#include <stdio.h>
#include "quetzal.h"

int main(void) {
  uint32_t start = qz_cycles32();
  printf("Hello from Quetzal!\n");
  printf("printf took %lu cycles\n", (unsigned long)(qz_cycles32() - start));
  return 0;  // exit(0) -> PASS
}
