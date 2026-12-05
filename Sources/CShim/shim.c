#include "shim.h"
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

int sp_shm_create(const char *name, size_t size) {
    int fd = shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
    if (fd < 0) return -1;
    if (ftruncate(fd, (off_t)size) != 0) { close(fd); shm_unlink(name); return -1; }
    return fd;
}
int sp_shm_open_readonly(const char *name) { return shm_open(name, O_RDONLY, 0); }
int sp_shm_unlink(const char *name) { return shm_unlink(name); }

#include <AudioToolbox/AudioToolbox.h>
#include <os/workgroup.h>

// AudioWorkIntervalCreate is the public way to make an interval workgroup. It is meant for
// auxiliary audio threads; the scheduling it buys is the same for any deadline-driven thread.
void *sp_interval_create(const char *name) {
    return (void *)AudioWorkIntervalCreate(name, OS_CLOCK_MACH_ABSOLUTE_TIME, NULL);
}
static _Thread_local os_workgroup_join_token_s sp_token;
int sp_interval_join(void *interval) {
    return os_workgroup_join((os_workgroup_t)interval, &sp_token);
}
// A thread must leave before it exits, or the system traps.
void sp_interval_leave(void *interval) {
    os_workgroup_leave((os_workgroup_t)interval, &sp_token);
}
int sp_interval_start(void *interval, uint64_t start, uint64_t deadline) {
    return os_workgroup_interval_start((os_workgroup_interval_t)interval, start, deadline, NULL);
}
int sp_interval_finish(void *interval) {
    return os_workgroup_interval_finish((os_workgroup_interval_t)interval, NULL);
}
