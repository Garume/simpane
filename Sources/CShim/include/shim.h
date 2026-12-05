#ifndef SIMPANE_SHIM_H
#define SIMPANE_SHIM_H
#include <stddef.h>
/// Creates a POSIX shared memory object of `size` bytes and returns its descriptor, or -1.
int sp_shm_create(const char *name, size_t size);
int sp_shm_open_readonly(const char *name);
int sp_shm_unlink(const char *name);
#include <stdint.h>
/// A work interval: tells the system's performance controller that the joined thread has
/// deadlines to meet, so it is given a fast core at speed instead of a slow one.
/// Times are in mach_absolute_time units. All return 0 on success.
void *sp_interval_create(const char *name);
int sp_interval_join(void *interval);
void sp_interval_leave(void *interval);
int sp_interval_start(void *interval, uint64_t start, uint64_t deadline);
int sp_interval_finish(void *interval);
#endif
