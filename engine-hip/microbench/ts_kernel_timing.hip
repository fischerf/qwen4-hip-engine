// GPU-side timestamps (wall_clock64 = s_memrealtime) written by a 1-thread kernel between work kernels.
// Checks: are the deltas plausible (spin A ~ 4x shorter than B), stable, and do they work inside a hipGraph?
#include <hip/hip_runtime.h>
#include <cstdio>
#include <vector>

#define CK(x) do { hipError_t e_ = (x); if (e_ != hipSuccess) { std::printf("%s failed: %s (line %d)\n", #x, hipGetErrorString(e_), __LINE__); return 1; } } while (0)

__global__ void spin(long long cycles, int * out) {
    long long t0 = clock64();
    while (clock64() - t0 < cycles) {}
    if (threadIdx.x == 0 && out) out[blockIdx.x] = 1;
}
__global__ void tiny(float * x) { x[threadIdx.x + blockIdx.x * blockDim.x] += 1.0f; }
__global__ void stamp(unsigned long long * slot) { *slot = wall_clock64(); }

int main() {
    int * d; CK(hipMalloc(&d, 4096));
    float * x; CK(hipMalloc(&x, 1 << 20));
    unsigned long long * ts; CK(hipMalloc(&ts, 4096 * 8));
    std::vector<unsigned long long> h(4096);
    hipStream_t s; CK(hipStreamCreateWithFlags(&s, hipStreamNonBlocking));
    int wclk = 0; CK(hipDeviceGetAttribute(&wclk, hipDeviceAttributeWallClockRate, 0));
    std::printf("wall clock rate: %d kHz\n", wclk);
    auto us = [&](int a, int b) { return (double)(h[b] - h[a]) * 1000.0 / (double)wclk; };

    for (int it = 0; it < 3; ++it) {
        stamp<<<1, 1, 0, s>>>(ts + 0);
        spin<<<1, 64, 0, s>>>(100000, d);
        stamp<<<1, 1, 0, s>>>(ts + 1);
        spin<<<1, 64, 0, s>>>(400000, d);
        stamp<<<1, 1, 0, s>>>(ts + 2);
        CK(hipStreamSynchronize(s));
        CK(hipMemcpy(h.data(), ts, 3 * 8, hipMemcpyDeviceToHost));
        std::printf("eager : A %.1f us  B %.1f us\n", us(0, 1), us(1, 2));
    }
    hipGraph_t g; hipGraphExec_t ge;
    CK(hipStreamBeginCapture(s, hipStreamCaptureModeThreadLocal));
    stamp<<<1, 1, 0, s>>>(ts + 0);
    spin<<<1, 64, 0, s>>>(100000, d);
    stamp<<<1, 1, 0, s>>>(ts + 1);
    spin<<<1, 64, 0, s>>>(400000, d);
    stamp<<<1, 1, 0, s>>>(ts + 2);
    CK(hipStreamEndCapture(s, &g));
    CK(hipGraphInstantiate(&ge, g, nullptr, nullptr, 0));
    for (int it = 0; it < 3; ++it) {
        CK(hipGraphLaunch(ge, s)); CK(hipStreamSynchronize(s));
        CK(hipMemcpy(h.data(), ts, 3 * 8, hipMemcpyDeviceToHost));
        std::printf("graph : A %.1f us  B %.1f us\n", us(0, 1), us(1, 2));
    }

    // 200 tiny kernels: stamp after each vs no stamps (total), eager and graph
    const int N = 200;
    for (int mode = 0; mode < 2; ++mode) {
        hipGraph_t g2, g3; hipGraphExec_t e2, e3;
        auto emit = [&](bool stamps) {
            stamp<<<1, 1, 0, s>>>(ts + 0);
            for (int i = 0; i < N; ++i) { tiny<<<64, 256, 0, s>>>(x); if (stamps) stamp<<<1, 1, 0, s>>>(ts + 1 + i); }
            stamp<<<1, 1, 0, s>>>(ts + N + 1);
        };
        if (mode == 1) {
            CK(hipStreamBeginCapture(s, hipStreamCaptureModeThreadLocal)); emit(true);  CK(hipStreamEndCapture(s, &g2));
            CK(hipGraphInstantiate(&e2, g2, nullptr, nullptr, 0));
            CK(hipStreamBeginCapture(s, hipStreamCaptureModeThreadLocal)); emit(false); CK(hipStreamEndCapture(s, &g3));
            CK(hipGraphInstantiate(&e3, g3, nullptr, nullptr, 0));
        }
        for (int it = 0; it < 3; ++it) {
            if (mode == 0) emit(true); else CK(hipGraphLaunch(e2, s));
            CK(hipStreamSynchronize(s)); CK(hipMemcpy(h.data(), ts, (N + 2) * 8, hipMemcpyDeviceToHost));
            const double with = us(0, N + 1);
            double mn = 1e9, mx = 0; for (int i = 0; i < N; ++i) { double v = us(i, i + 1); mn = v < mn ? v : mn; mx = v > mx ? v : mx; }
            if (mode == 0) emit(false); else CK(hipGraphLaunch(e3, s));
            CK(hipStreamSynchronize(s)); CK(hipMemcpy(h.data(), ts, (N + 2) * 8, hipMemcpyDeviceToHost));
            const double without = us(0, N + 1);
            std::printf("%s 200 tiny kernels: with stamps %.1f us (per kernel+stamp %.2f, min %.2f max %.2f) | without %.1f us (%.2f/kernel)\n",
                        mode ? "graph" : "eager", with, with / N, mn, mx, without, without / N);
        }
    }
    return 0;
}
