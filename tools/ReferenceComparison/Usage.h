#pragma once
#include <libproc.h>
#include <mach/mach_time.h>
#include <stdint.h>
#include <sys/resource.h>
#include <unistd.h>

// Process counters only. They do not include work attributed to other services.
typedef struct {
    uint64_t cpu_ns, footprint, peak_footprint, bytes_read, bytes_written, energy_nj;
    int valid;
} ReferenceUse;

static inline ReferenceUse referenceUsageFor(pid_t pid) {
    struct rusage_info_v6 info = {0};
    mach_timebase_info_data_t timebase = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&info) != 0 ||
        mach_timebase_info(&timebase) != KERN_SUCCESS || !timebase.denom) {
        return (ReferenceUse){0};
    }
    uint64_t cpu = (uint64_t)(((__uint128_t)info.ri_user_time + info.ri_system_time)
                              * timebase.numer / timebase.denom);
    return (ReferenceUse){cpu, info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint,
                          info.ri_diskio_bytesread, info.ri_diskio_byteswritten, info.ri_energy_nj, 1};
}

static inline ReferenceUse referenceUsage(void) {
    return referenceUsageFor(getpid());
}
