// Breaks down the host<->GPU round trip into variants to see which part costs what.
// Usage: sync_variants [spin|yield|blocking]   (device schedule flag, default = runtime default/auto)
#include <hip/hip_runtime.h>
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <vector>
#define CK(x) do { hipError_t e = (x); if (e != hipSuccess) { printf("HIP error %s at line %d\n", hipGetErrorString(e), __LINE__); exit(1); } } while (0)

__global__ void k_empty(int * p) { if (threadIdx.x == 0 && p) p[blockIdx.x] = 1; }
// writes a sequence number straight into (host-mapped) memory
__global__ void k_flag(volatile int * f, int v) { if (threadIdx.x == 0) { __threadfence_system(); *f = v; __threadfence_system(); } }

static double now_us() { return std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now().time_since_epoch()).count(); }

template <class F> static void run(const char * name, F && body, int iters = 400) {
    for (int i = 0; i < 20; i++) body(i);  // warmup
    std::vector<double> t(iters);
    for (int i = 0; i < iters; i++) { double a = now_us(); body(1000 + i); t[i] = now_us() - a; }
    std::sort(t.begin(), t.end());
    double sum = 0; for (double x : t) sum += x;
    printf("  %-52s p10 %7.1f | median %7.1f | p90 %7.1f | mean %7.1f us\n", name, t[iters / 10], t[iters / 2], t[iters * 9 / 10], sum / iters);
}

int main(int argc, char ** argv) {
    setvbuf(stdout, nullptr, _IONBF, 0);
    const char * mode = argc > 1 ? argv[1] : "auto";
    if (!strcmp(mode, "spin"))     CK(hipSetDeviceFlags(hipDeviceScheduleSpin));
    if (!strcmp(mode, "yield"))    CK(hipSetDeviceFlags(hipDeviceScheduleYield));
    if (!strcmp(mode, "blocking")) CK(hipSetDeviceFlags(hipDeviceScheduleBlockingSync));
    hipStream_t s; CK(hipStreamCreateWithFlags(&s, hipStreamNonBlocking));
    int * d; CK(hipMalloc(&d, 4096 * sizeof(int)));
    int * h; CK(hipHostMalloc(&h, 64));
    int * hc; CK(hipHostMalloc(&hc, 64, hipHostMallocMapped | hipHostMallocCoherent));
    int * hc_dev; CK(hipHostGetDevicePointer((void **)&hc_dev, hc, 0));
    hipEvent_t ev; CK(hipEventCreateWithFlags(&ev, hipEventDisableTiming));
    hipDeviceProp_t p; CK(hipGetDeviceProperties(&p, 0));
    printf("%s | schedule mode: %s\n", p.name, mode);

    run("A launch + streamSync", [&](int) { hipLaunchKernelGGL(k_empty, dim3(1), dim3(64), 0, s, d); CK(hipStreamSynchronize(s)); });
    run("B launch + D2H memcpyAsync(4B) + streamSync", [&](int) {
        hipLaunchKernelGGL(k_empty, dim3(1), dim3(64), 0, s, d);
        CK(hipMemcpyAsync(h, d, 4, hipMemcpyDeviceToHost, s)); CK(hipStreamSynchronize(s)); });
    run("C launch + eventRecord + eventSync", [&](int) {
        hipLaunchKernelGGL(k_empty, dim3(1), dim3(64), 0, s, d); CK(hipEventRecord(ev, s)); CK(hipEventSynchronize(ev)); });
    run("D kernel writes mapped host mem + streamSync", [&](int i) {
        hipLaunchKernelGGL(k_flag, dim3(1), dim3(64), 0, s, hc_dev, i); CK(hipStreamSynchronize(s));
        if (*(volatile int *)hc != i) printf("    mismatch D\n"); });
    if (argc > 2) run("E kernel writes mapped host mem + host spin (no sync)", [&](int i) {
        hipLaunchKernelGGL(k_flag, dim3(1), dim3(64), 0, s, hc_dev, i);
        double t0 = now_us(); while (*(volatile int *)hc != i) { if (now_us() - t0 > 200000) { printf("    E: flag never seen by host (timeout)\n"); exit(2); } } });
    run("E2 mapped host mem, launch + 1x streamQuery + host spin", [&](int i) {
        hipLaunchKernelGGL(k_flag, dim3(1), dim3(64), 0, s, hc_dev, i); (void)hipStreamQuery(s);
        double t0 = now_us(); while (*(volatile int *)hc != i) { if (now_us() - t0 > 200000) { printf("    E2: flag never seen by host (timeout)\n"); exit(4); } } });
    run("F streamQuery spin after launch", [&](int) {
        hipLaunchKernelGGL(k_empty, dim3(1), dim3(64), 0, s, d); double t0 = now_us(); while (hipStreamQuery(s) == hipErrorNotReady) { if (now_us() - t0 > 200000) { printf("    F: timeout\n"); exit(3); } } });
    // G: 20 back-to-back kernels then one D2H + sync (cost of a sync amortized over a small "step")
    run("G 20 launches + D2H + streamSync (per step)", [&](int) {
        for (int k = 0; k < 20; k++) hipLaunchKernelGGL(k_empty, dim3(64), dim3(64), 0, s, d);
        CK(hipMemcpyAsync(h, d, 4, hipMemcpyDeviceToHost, s)); CK(hipStreamSynchronize(s)); }, 200);
    run("H blocking hipMemcpy D2H 4B (null stream)", [&](int) { CK(hipMemcpy(h, d, 4, hipMemcpyDeviceToHost)); });
    return 0;
}
