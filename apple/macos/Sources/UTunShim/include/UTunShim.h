#ifndef UTunShim_h
#define UTunShim_h

#include <stddef.h>
#include <sys/types.h>

int db_utun_open(char *name, size_t name_length);
ssize_t db_utun_read(int fd, void *buffer, size_t length);
ssize_t db_utun_write(int fd, const void *packet, size_t length);

#endif
