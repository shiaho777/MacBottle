#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
struct WMTMemoryKeeper;
#include "winemetal_thunks.h"
static void _WMTGetMemoryState(void *obj);
#include "mullion-icb-pool.h"
#include "mullion-gpu.h"

static void _WMTGetMemoryState(void *obj) {
  struct unixcall_get_memory_state *state = obj;
  int level = 4;
  size_t n = sizeof(level);
  if (sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &n, NULL, 0))
    exit(80);
  state->ret_pressure = level;
  vm_statistics64_data_t stats;
  mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
  mach_port_t host = mach_host_self();
  if (host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&stats, &count) != KERN_SUCCESS)
    exit(81);
  mach_port_deallocate(mach_task_self(), host);
  state->ret_available =
      ((uint64_t)stats.free_count + MIN(stats.inactive_count, stats.external_page_count)) * vm_page_size;
  mb_memory_tick(level, clock_gettime_nsec_np(CLOCK_MONOTONIC));
}

int main(void) {
  @autoreleasepool {
    id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
    id<MTLCommandQueue> queue = [gpu newCommandQueue];
    id<MTLBuffer> buf = [gpu newBufferWithLength:65536 options:MTLResourceStorageModeShared];
    MTLIndirectCommandBufferDescriptor *desc = [MTLIndirectCommandBufferDescriptor new];
    desc.commandTypes = MTLIndirectCommandTypeDrawIndexed;
    desc.inheritPipelineState = YES;
    desc.inheritBuffers = YES;
    if (!gpu || !queue || !buf || !mb_chunks)
      return 1;
    uint64_t start = gpu.currentAllocatedSize;
    MBICB key = {.device = gpu, .count = MB_ICB_STREAM_SLOTS};
    id first = mb_acquire(key, desc);
    if (!first)
      return 3;
    uint64_t size = [(id<MTLIndirectCommandBuffer>)first allocatedSize];
    if (!mb_reference(first, false))
      return 4;
    for (unsigned i = 0; i < 40; i++) {
      id obj = mb_take(key);
      if (obj != first || !mb_reference(obj, false))
        return 5;
    }
    uint64_t before = gpu.currentAllocatedSize;
    for (unsigned i = 1; i <= 16; i++) {
      @autoreleasepool {
        id<MTLCommandBuffer> buffer = [queue commandBuffer];
        mb_track_buffer(buffer);
        id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
        [blit fillBuffer:buf range:NSMakeRange(0, buf.length) value:i];
        [blit endEncoding];
        [buffer commit];
        [buffer waitUntilCompleted];
        if (buffer.error || ((unsigned char *)buf.contents)[65535] != i)
          return 6;
      }
      usleep(100000);
    }
    printf("start=%llu icb=%llu before=%llu after=%llu idle=%llu live=%llu\n", start, size, before,
           (uint64_t)gpu.currentAllocatedSize, mb_idle_bytes, mb_live_bytes);
    bool retired = !mb_idle_bytes && !mb_live_bytes;
    mb_trim(0, 0);
    [desc release];
    [buf release];
    [queue release];
    [gpu release];
    return retired ? 0 : 7;
  }
}
