// Does hipEventElapsedTime work for events recorded inside a captured hipGraph on Windows HIP?
// Kernel A spins ~a_us, kernel B spins ~b_us; events e0 | A | e1 | B | e2 recorded inside the capture.
#include <hip/hip_runtime.h>
#include <cstdio>
#include <vector>

#define CK(x) do { hipError_t e_ = (x); if (e_ != hipSuccess) { std::printf("%s failed: %s (line %d)\n", #x, hipGetErrorString(e_), __LINE__); return 1; } } while (0)

__global__ void spin(long long cycles, int * out) {
    long long t0 = clock64();
    while (clock64() - t0 < cycles) {}
    if (threadIdx.x == 0 && out) out[blockIdx.x] = 1;
}

int main() {
    int * d; CK(hipMalloc(&d, 4096));
    hipStream_t s; CK(hipStreamCreateWithFlags(&s, hipStreamNonBlocking));
    int clk_khz = 0; CK(hipDeviceGetAttribute(&clk_khz, hipDeviceAttributeClockRate, 0));
    std::printf("clock64 rate attr: %d kHz\n", clk_khz);
    std::vector<hipEvent_t> ev(3);
    for (auto & e : ev) CK(hipEventCreate(&e));

    // Eager reference
    for (int it = 0; it < 3; ++it) {
        CK(hipEventRecord(ev[0], s));
        spin<<<1, 64, 0, s>>>(100000, d);
        CK(hipEventRecord(ev[1], s));
        spin<<<1, 64, 0, s>>>(400000, d);
        CK(hipEventRecord(ev[2], s));
        CK(hipStreamSynchronize(s));
        float a, b; CK(hipEventElapsedTime(&a, ev[0], ev[1])); CK(hipEventElapsedTime(&b, ev[1], ev[2]));
        std::printf("eager : A %.1f us  B %.1f us\n", a * 1000, b * 1000);
    }

    hipGraph_t g; hipGraphExec_t ge;
    CK(hipStreamBeginCapture(s, hipStreamCaptureModeThreadLocal));
    CK(hipEventRecord(ev[0], s));
    spin<<<1, 64, 0, s>>>(100000, d);
    CK(hipEventRecord(ev[1], s));
    spin<<<1, 64, 0, s>>>(400000, d);
    CK(hipEventRecord(ev[2], s));
    CK(hipStreamEndCapture(s, &g));
    size_t n = 0; CK(hipGraphGetNodes(g, nullptr, &n));
    std::printf("graph nodes: %zu\n", n);
    CK(hipGraphInstantiate(&ge, g, nullptr, nullptr, 0));
    for (int it = 0; it < 3; ++it) {
        CK(hipGraphLaunch(ge, s));
        CK(hipStreamSynchronize(s));
        float a = -1, b = -1;
        hipError_t ea = hipEventElapsedTime(&a, ev[0], ev[1]);
        hipError_t eb = hipEventElapsedTime(&b, ev[1], ev[2]);
        std::printf("graph : A %.1f us (%s)  B %.1f us (%s)\n", a * 1000, hipGetErrorString(ea), b * 1000, hipGetErrorString(eb));
    }

    // Many tiny kernels with an event after each: does event recording add a big gap?
    const int N = 200;
    std::vector<hipEvent_t> evs(N + 1);
    for (auto & e : evs) CK(hipEventCreate(&e));
    hipGraph_t g2; hipGraphExec_t ge2; hipGraph_t g3; hipGraphExec_t ge3;
    CK(hipStreamBeginCapture(s, hipStreamCaptureModeThreadLocal));
    CK(hipEventRecord(evs[0], s));
    for (int i = 0; i < N; ++i) { spin<<<1, 64, 0, s>>>(2000, d); CK(hipEventRecord(evs[i + 1], s)); }
    CK(hipStreamEndCapture(s, &g2));
    CK(hipGraphInstantiate(&ge2, g2, nullptr, nullptr, 0));
    CK(hipStreamBeginCapture(s, hipStreamCaptureModeThreadLocal));
    CK(hipEventRecord(evs[0], s));
    for (int i = 0; i < N; ++i) spin<<<1, 64, 0, s>>>(2000, d);
    CK(hipEventRecord(evs[N], s));
    CK(hipStreamEndCapture(s, &g3));
    CK(hipGraphInstantiate(&ge3, g3, nullptr, nullptr, 0));
    for (int it = 0; it < 3; ++it) {
        CK(hipGraphLaunch(ge2, s)); CK(hipStreamSynchronize(s));
        float tot; CK(hipEventElapsedTime(&tot, evs[0], evs[N]));
        CK(hipGraphLaunch(ge3, s)); CK(hipStreamSynchronize(s));
        float tot3; CK(hipEventElapsedTime(&tot3, evs[0], evs[N]));
        std::printf("200 tiny kernels: with event after each %.1f us (%.2f us/kernel), without %.1f us (%.2f us/kernel)\n",
                    tot * 1000, tot * 1000 / N, tot3 * 1000, tot3 * 1000 / N);
    }
    return 0;
}
