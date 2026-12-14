// Measures GPU launch overhead: plain async launches and hipGraph replay of N empty kernels.
#include <hip/hip_runtime.h>
#include <chrono>
#include <cstdio>
#define CK(x) do { hipError_t e = (x); if (e != hipSuccess) { printf("HIP error %s at %d\n", hipGetErrorString(e), __LINE__); return 1; } } while (0)
__global__ void k_empty(int * p) { if (threadIdx.x == 0 && p) p[blockIdx.x] = 1; }
static double now_us() { return std::chrono::duration<double, std::micro>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
int main() {
    hipStream_t s; CK(hipStreamCreate(&s));
    int * d; CK(hipMalloc(&d, 4096 * sizeof(int)));
    const int N = 400;   // ~ kernels per decode step of a fused MoE engine
    for (int i = 0; i < 50; i++) hipLaunchKernelGGL(k_empty, dim3(64), dim3(64), 0, s, d);
    CK(hipStreamSynchronize(s));
    // 1) plain launches
    double t0 = now_us();
    for (int r = 0; r < 10; r++) { for (int i = 0; i < N; i++) hipLaunchKernelGGL(k_empty, dim3(64), dim3(64), 0, s, d); CK(hipStreamSynchronize(s)); }
    double plain = (now_us() - t0) / (10.0 * N);
    // 2) graph of N kernels
    hipGraph_t g; hipGraphExec_t ge;
    CK(hipStreamBeginCapture(s, hipStreamCaptureModeGlobal));
    for (int i = 0; i < N; i++) hipLaunchKernelGGL(k_empty, dim3(64), dim3(64), 0, s, d);
    CK(hipStreamEndCapture(s, &g)); CK(hipGraphInstantiate(&ge, g, nullptr, nullptr, 0));
    CK(hipGraphLaunch(ge, s)); CK(hipStreamSynchronize(s));
    t0 = now_us();
    for (int r = 0; r < 20; r++) { CK(hipGraphLaunch(ge, s)); CK(hipStreamSynchronize(s)); }
    double graph = (now_us() - t0) / (20.0 * N);
    // 3) round trip: one tiny kernel + 4-byte D2H + sync (per-token host sync cost)
    int * h; CK(hipHostMalloc(&h, 64));
    t0 = now_us();
    for (int r = 0; r < 200; r++) { hipLaunchKernelGGL(k_empty, dim3(1), dim3(64), 0, s, d); CK(hipMemcpyAsync(h, d, 4, hipMemcpyDeviceToHost, s)); CK(hipStreamSynchronize(s)); }
    double rt = (now_us() - t0) / 200.0;
    hipDeviceProp_t p; CK(hipGetDeviceProperties(&p, 0));
    printf("%s | plain launch %.1f us/kernel | hipGraph replay %.1f us/kernel (%d-node graph = %.2f ms) | launch+D2H+sync round trip %.1f us\n",
           p.name, plain, graph, N, graph * N / 1000.0, rt);
    return 0;
}
