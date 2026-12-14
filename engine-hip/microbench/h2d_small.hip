// Cost of small host->device transfers inside a stream, measured with GPU wall-clock stamp kernels:
//   (a) hipMemcpyAsync H2D 16 KB from pinned memory (SDMA / blit)
//   (b) hipMemcpyAsync H2D 4 B from pageable memory (staged)
//   (c) zero-copy: a kernel reads the 16 KB directly from pinned (host-mapped) memory and writes device memory
//   (d) hipMemcpyAsync D2D 32 KB, (e) plain small kernel for reference
#include <hip/hip_runtime.h>
#include <cstdio>
#include <vector>

#define CK(x) do { hipError_t e_ = (x); if (e_ != hipSuccess) { std::printf("%s failed: %s (line %d)\n", #x, hipGetErrorString(e_), __LINE__); return 1; } } while (0)

__global__ void stamp(unsigned long long * slot) { *slot = wall_clock64(); }
__global__ void copy_from_host(const float4 * __restrict__ src, float4 * __restrict__ dst, int n4) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n4) dst[i] = src[i];
}
__global__ void tiny(float * x) { x[threadIdx.x] += 1.0f; }

int main() {
    const int N = 4096; // floats = 16 KB
    float * h_pin = nullptr; CK(hipHostMalloc((void **)&h_pin, N * sizeof(float), hipHostMallocDefault));
    for (int i = 0; i < N; ++i) h_pin[i] = (float)i;
    float * d; CK(hipMalloc(&d, 2 * N * sizeof(float)));
    float * d2; CK(hipMalloc(&d2, 2 * N * sizeof(float)));
    unsigned long long * ts; CK(hipMalloc(&ts, 64 * 8));
    std::vector<unsigned long long> h(64);
    hipStream_t s; CK(hipStreamCreateWithFlags(&s, hipStreamNonBlocking));
    int wclk = 0; CK(hipDeviceGetAttribute(&wclk, hipDeviceAttributeWallClockRate, 0));
    auto us = [&](int a, int b) { return (double)(h[b] - h[a]) * 1000.0 / (double)wclk; };
    float * h_dev = nullptr; CK(hipHostGetDevicePointer((void **)&h_dev, h_pin, 0));
    int32_t pageable = 42;

    for (int it = 0; it < 6; ++it) {
        int k = 0;
        stamp<<<1, 1, 0, s>>>(ts + k++);
        tiny<<<1, 64, 0, s>>>(d2);                                                          stamp<<<1, 1, 0, s>>>(ts + k++);
        CK(hipMemcpyAsync(d, h_pin, N * sizeof(float), hipMemcpyHostToDevice, s));         stamp<<<1, 1, 0, s>>>(ts + k++);
        CK(hipMemcpyAsync(d2, &pageable, sizeof(int32_t), hipMemcpyHostToDevice, s));      stamp<<<1, 1, 0, s>>>(ts + k++);
        copy_from_host<<<(N / 4 + 255) / 256, 256, 0, s>>>((const float4 *)h_dev, (float4 *)d, N / 4); stamp<<<1, 1, 0, s>>>(ts + k++);
        CK(hipMemcpyAsync(d2, d, 2 * N * sizeof(float), hipMemcpyDeviceToDevice, s));      stamp<<<1, 1, 0, s>>>(ts + k++);
        tiny<<<1, 64, 0, s>>>(d2);                                                          stamp<<<1, 1, 0, s>>>(ts + k++);
        CK(hipStreamSynchronize(s));
        CK(hipMemcpy(h.data(), ts, k * 8, hipMemcpyDeviceToHost));
        std::printf("tiny %.1f | H2D pinned 16KB %.1f | H2D pageable 4B %.1f | zero-copy kernel 16KB %.1f | D2D 32KB %.1f | tiny %.1f  (us, incl. ~2 us stamp)\n",
                    us(0, 1), us(1, 2), us(2, 3), us(3, 4), us(4, 5), us(5, 6));
    }
    // correctness of the zero-copy path
    std::vector<float> back(N);
    CK(hipMemcpy(back.data(), d, N * sizeof(float), hipMemcpyDeviceToHost));
    int bad = 0; for (int i = 0; i < N; ++i) bad += back[i] != (float)i;
    std::printf("zero-copy result: %s\n", bad ? "MISMATCH" : "OK");
    return 0;
}
