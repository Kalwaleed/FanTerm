#include "CFanSys.h"
#include <mach/mach_time.h>

kern_return_t fan_smc_call(io_connect_t connection, fan_smc_block *block) {
    fan_smc_block reply = {0};
    size_t size = sizeof(reply);
    kern_return_t kr = IOConnectCallStructMethod(connection, 2, block, sizeof(*block), &reply, &size);
    if (kr == KERN_SUCCESS) *block = reply;
    return kr;
}

int64_t fan_cpu_nanoseconds(int pid) {
    struct rusage_info_v4 info;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&info) != 0) return -1;
    // The kernel reports these fields in mach time units, not in nanoseconds.
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    return (int64_t)((info.ri_user_time + info.ri_system_time) * base.numer / base.denom);
}
