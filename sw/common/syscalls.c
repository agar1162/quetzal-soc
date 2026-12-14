// Minimal newlib syscalls for the Quetzal simulation platform.
#include <errno.h>
#include <stddef.h>
#include <sys/stat.h>
#include "quetzal.h"

#undef errno
extern int errno;

extern char _end[];        // end of .bss, from link.ld
extern char __heap_limit[];

void _exit(int code) {
  QZ_TOHOST = ((uint32_t)code << 1) | 1u;  // exit(0) -> 1 -> PASS
  for (;;) {}
}

int _write(int fd, const char *buf, int len) {
  (void)fd;
  for (int i = 0; i < len; i++) QZ_CONSOLE = (uint8_t)buf[i];
  return len;
}

void *_sbrk(ptrdiff_t incr) {
  static char *brk = _end;
  if (brk + incr > __heap_limit) {
    errno = ENOMEM;
    return (void *)-1;
  }
  char *old = brk;
  brk += incr;
  return old;
}

int _read(int fd, char *buf, int len) { (void)fd; (void)buf; (void)len; return 0; }
int _close(int fd) { (void)fd; return -1; }
int _lseek(int fd, int off, int whence) { (void)fd; (void)off; (void)whence; return 0; }
int _isatty(int fd) { (void)fd; return 1; }
int _fstat(int fd, struct stat *st) { (void)fd; st->st_mode = S_IFCHR; return 0; }
int _getpid(void) { return 1; }
int _kill(int pid, int sig) { (void)pid; (void)sig; errno = EINVAL; return -1; }
