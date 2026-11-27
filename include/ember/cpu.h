// cpu.h - CPU fallback and compatibility layer for Ember when CUDA is not present
#pragma once

#ifndef __CUDACC__

#include <cmath>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <vector>
#include <thread>
#include <queue>
#include <functional>
#include <mutex>
#include <condition_variable>
#include <atomic>

#ifndef __host__
#define __host__
#endif
#ifndef __device__
#define __device__
#endif
#ifndef __global__
#define __global__ inline
#endif
#ifndef __constant__
#define __constant__ inline
#endif
#ifndef __forceinline__
#define __forceinline__ inline __attribute__((always_inline))
#endif
#ifndef __noinline__
#define __noinline__ __attribute__((noinline))
#endif

inline float rsqrtf(float x) { return 1.0f / std::sqrt(x); }

// CUDA vector types
struct float2 { float x, y; };
struct alignas(16) float4 { float x, y, z, w; };
struct alignas(16) int4 { int x, y, z, w; };
struct uchar4 { unsigned char x, y, z, w; };
struct dim3 {
  unsigned int x, y, z;
  constexpr dim3(unsigned int x = 1, unsigned int y = 1, unsigned int z = 1) : x(x), y(y), z(z) {}
};

inline float2 make_float2(float x, float y) { return float2{x, y}; }
inline float4 make_float4(float x, float y, float z, float w) { return float4{x, y, z, w}; }
inline int4 make_int4(int x, int y, int z, int w) { return int4{x, y, z, w}; }
inline uchar4 make_uchar4(unsigned char x, unsigned char y, unsigned char z, unsigned char w) { return uchar4{x, y, z, w}; }

// CUDA intrinsics emulation
template <typename T>
inline T __ldg(const T* ptr) { return *ptr; }

inline int __float_as_int(float f) {
  int i;
  std::memcpy(&i, &f, sizeof(i));
  return i;
}

inline float __int_as_float(int i) {
  float f;
  std::memcpy(&f, &i, sizeof(f));
  return f;
}

inline unsigned int atomicAdd(unsigned int* addr, unsigned int val) {
  return __sync_fetch_and_add(addr, val);
}

// Global min/max for CUDA compatibility
using std::min;
using std::max;

// CUDA runtime API emulation
typedef int cudaError_t;
constexpr int cudaSuccess = 0;
constexpr int cudaMemcpyHostToDevice = 1;
constexpr int cudaMemcpyDeviceToHost = 2;
constexpr int cudaMemcpyDeviceToDevice = 3;
typedef struct CUstream_st* cudaStream_t;

inline const char* cudaGetErrorString(cudaError_t) { return "success"; }
inline cudaError_t cudaGetLastError() { return cudaSuccess; }
inline cudaError_t cudaDeviceSynchronize() { return cudaSuccess; }

inline cudaError_t cudaMalloc(void** ptr, size_t size) {
  if (!ptr) return 1;
  void* p = nullptr;
  size_t allocSize = std::max<size_t>(16, (size + 15) & ~size_t(15));
  if (posix_memalign(&p, 64, allocSize) == 0 && p) {
    *ptr = p;
    return cudaSuccess;
  }
  *ptr = std::malloc(allocSize);
  return *ptr ? cudaSuccess : 1;
}

template <typename T>
inline cudaError_t cudaMalloc(T** ptr, size_t size) {
  return cudaMalloc(reinterpret_cast<void**>(ptr), size);
}

inline cudaError_t cudaFree(void* ptr) {
  std::free(ptr);
  return cudaSuccess;
}

inline cudaError_t cudaMemset(void* devPtr, int value, size_t count) {
  std::memset(devPtr, value, count);
  return cudaSuccess;
}

inline cudaError_t cudaMemcpy(void* dst, const void* src, size_t count, int /*kind*/ = 0) {
  std::memcpy(dst, src, count);
  return cudaSuccess;
}

#define cudaMemcpyToSymbol(symbol, src, count) (std::memcpy(&(symbol), (src), (count)), cudaSuccess)
#define cudaMemcpyFromSymbol(dst, symbol, count) (std::memcpy((dst), &(symbol), (count)), cudaSuccess)

inline cudaError_t cudaMemGetInfo(size_t* freeB, size_t* totB) {
  if (freeB) *freeB = (size_t)64 * 1024 * 1024 * 1024ULL;
  if (totB) *totB = (size_t)64 * 1024 * 1024 * 1024ULL;
  return cudaSuccess;
}

namespace ember {

class ThreadPool {
public:
  static ThreadPool& instance() {
    static ThreadPool pool;
    return pool;
  }

  void parallelFor(int n, const std::function<void(int start, int end)>& fn) {
    if (n <= 0) return;
    int numThreads = (int)workers.size() + 1;
    int numTasks = std::max(1, std::min(n, numThreads * 8));
    int chunkSize = (n + numTasks - 1) / numTasks;
    numTasks = (n + chunkSize - 1) / chunkSize;

    std::atomic<int> tasksRemaining{numTasks};
    std::mutex doneMtx;
    std::condition_variable cvDone;

    {
      std::lock_guard<std::mutex> lock(queueMtx);
      for (int i = 0; i < numTasks; i++) {
        int start = i * chunkSize;
        int end = std::min(start + chunkSize, n);
        tasks.push([&fn, start, end, &tasksRemaining, &doneMtx, &cvDone]() {
          fn(start, end);
          if (--tasksRemaining == 0) {
            std::lock_guard<std::mutex> lk(doneMtx);
            cvDone.notify_one();
          }
        });
      }
    }
    cvTask.notify_all();

    while (tasksRemaining > 0) {
      std::function<void()> task;
      {
        std::lock_guard<std::mutex> lock(queueMtx);
        if (!tasks.empty()) {
          task = std::move(tasks.front());
          tasks.pop();
        }
      }
      if (task) {
        task();
      } else {
        break;
      }
    }

    if (tasksRemaining > 0) {
      std::unique_lock<std::mutex> lk(doneMtx);
      cvDone.wait(lk, [&tasksRemaining]() { return tasksRemaining == 0; });
    }
  }

  void parallelFor2D(int W, int H, const std::function<void(int x, int y)>& fn) {
    parallelFor(H, [&](int yStart, int yEnd) {
      for (int y = yStart; y < yEnd; y++) {
        for (int x = 0; x < W; x++) {
          fn(x, y);
        }
      }
    });
  }

  ThreadPool() : stop(false) {
    int numThreads = std::thread::hardware_concurrency();
    if (numThreads <= 0) numThreads = 4;
    for (int i = 0; i < numThreads - 1; i++) {
      workers.emplace_back([this]() {
        while (true) {
          std::function<void()> task;
          {
            std::unique_lock<std::mutex> lock(queueMtx);
            cvTask.wait(lock, [this]() { return stop || !tasks.empty(); });
            if (stop && tasks.empty()) return;
            if (!tasks.empty()) {
              task = std::move(tasks.front());
              tasks.pop();
            }
          }
          if (task) {
            task();
          }
        }
      });
    }
  }

  ~ThreadPool() {
    {
      std::lock_guard<std::mutex> lock(queueMtx);
      stop = true;
    }
    cvTask.notify_all();
    for (auto& w : workers) {
      if (w.joinable()) w.join();
    }
  }

private:
  std::vector<std::thread> workers;
  std::queue<std::function<void()>> tasks;
  std::mutex queueMtx;
  std::condition_variable cvTask;
  bool stop;
};

inline void parallelFor2D(int W, int H, const std::function<void(int x, int y)>& fn) {
  ThreadPool::instance().parallelFor2D(W, H, fn);
}

} // namespace ember

#endif // !__CUDACC__
