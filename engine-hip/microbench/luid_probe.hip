// Prints the Windows adapter LUID of each HIP device (to find the right "\GPU Adapter Memory" perf-counter instance).
#include <hip/hip_runtime.h>
#include <cstdio>
#include <cstring>
#include <cstdint>
int main() {
    int n = 0;
    if (hipGetDeviceCount(&n) != hipSuccess) { printf("hipGetDeviceCount failed\n"); return 1; }
    for (int i = 0; i < n; i++) {
        hipDeviceProp_t p;
        if (hipGetDeviceProperties(&p, i) != hipSuccess) continue;
        uint32_t lo = 0; int32_t hi = 0;
        memcpy(&lo, p.luid, 4); memcpy(&hi, p.luid + 4, 4);
        printf("device %d: %s %s  luid_0x%08x_0x%08x  (perf counter instance luid_0x%08x_0x%08x_phys_0)\n",
               i, p.name, p.gcnArchName, (unsigned)hi, lo, (unsigned)hi, lo);
    }
    return 0;
}
