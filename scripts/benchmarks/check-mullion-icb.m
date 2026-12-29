#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <assert.h>
#include <mach/mach.h>
#include <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <unistd.h>
struct WMTMemoryKeeper;
#include "winemetal_thunks.h"

static uint64_t available = 16ull << 30, allocated, calls;
static int pressure = DISPATCH_MEMORYPRESSURE_NORMAL;
static uint64_t bytes = 668942336;
static void _WMTGetMemoryState(void *obj);
#include "mullion-icb-pool.h"
#include "mullion-gpu.h"

static int API_AVAILABLE(macos(26.0)) check_gpu(void) {
  id<MTLDevice> gpu = MTLCreateSystemDefaultDevice();
  id<MTLCommandQueue> legacy = [gpu newCommandQueue];
  id<MTL4CommandQueue> queue = [gpu newMTL4CommandQueue];
  id<MTL4CommandAllocator> allocator = [gpu newCommandAllocator];
  id<MTL4CommandBuffer> commands = [gpu newCommandBuffer];
  id<MTLBuffer> data = [gpu newBufferWithLength:65536 options:MTLResourceStorageModeShared];
  MTLResidencySetDescriptor *desc = [MTLResidencySetDescriptor new];
  id<MTLResidencySet> set = [gpu newResidencySetWithDescriptor:desc error:NULL];
  if (!legacy || !queue || !allocator || !commands || !data || !set)
    return 1;
  mb_resource(data, MBBuffer, nil, 0, nil);
  if (mb_trace_gpu) {
    assert(mb_live_resource_bytes[MBBuffer] == data.allocatedSize);
    MTLHeapDescriptor *layout = [MTLHeapDescriptor new];
    layout.size = 2 << 20;
    layout.type = MTLHeapTypePlacement;
    layout.storageMode = MTLStorageModeShared;
    id<MTLHeap> heap = [gpu newHeapWithDescriptor:layout];
    id<MTLBuffer> slice = [heap newBufferWithLength:1 << 20 options:MTLResourceStorageModeShared offset:0];
    assert(heap && slice);
    mb_resource(heap, MBHeap, nil, 0, nil);
    mb_resource(slice, MBPlacedBuffer, heap, 0, nil);
    assert(mb_live_resource_bytes[MBHeap] == heap.size);
    assert(mb_live_resource_bytes[MBPlacedBuffer] == slice.allocatedSize);
    [slice release];
    [heap release];
    [layout release];
    assert(!mb_live_resource_bytes[MBHeap] && !mb_live_resource_bytes[MBPlacedBuffer]);
  }
  [set addAllocation:data];
  [set commit];
  [queue addResidencySet:set];
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  for (unsigned i = 1; i <= 6; i++) {
    if (i % 2) {
      id<MTLCommandBuffer> buffer = [legacy commandBuffer];
      mb_track_buffer(buffer);
      id<MTLBlitCommandEncoder> blit = [buffer blitCommandEncoder];
      [blit fillBuffer:data range:NSMakeRange(0, data.length) value:i];
      [blit endEncoding];
      [buffer commit];
      [buffer waitUntilCompleted];
      if (buffer.error)
        return 2;
    } else {
      [allocator reset];
      [commands beginCommandBufferWithAllocator:allocator];
      id<MTL4ComputeCommandEncoder> compute = [commands computeCommandEncoder];
      [compute fillBuffer:data range:NSMakeRange(0, data.length) value:i];
      [compute endEncoding];
      [commands endCommandBuffer];
      MTL4CommitOptions *options = [MTL4CommitOptions new];
      __block bool failed = false;
      [options addFeedbackHandler:^(id<MTL4CommitFeedback> feedback) {
        failed = feedback.error != nil;
        mb_feedback(gpu, feedback.GPUStartTime, feedback.GPUEndTime, failed, false, true);
        dispatch_semaphore_signal(done);
      }];
      [queue commit:&commands count:1 options:options];
      [options release];
      if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC)) || failed)
        return 3;
    }
    for (NSUInteger j = 0; j < data.length; j++)
      if (((uint8_t *)data.contents)[j] != i)
        return 4;
  }
  dispatch_release(done);
  [queue removeResidencySet:set];
  [set release];
  [desc release];
  [data release];
  [commands release];
  [allocator release];
  [queue release];
  [legacy release];
  [gpu release];
  return 0;
}

static void _WMTGetMemoryState(void *obj) {
  struct unixcall_get_memory_state *state = obj;
  state->ret_pressure = pressure;
  state->ret_available = available;
  mb_memory_tick(pressure, clock_gettime_nsec_np(CLOCK_MONOTONIC));
}

@interface MockBuffer : NSObject
@end
@implementation MockBuffer
- (NSUInteger)allocatedSize { return bytes; }
- (void)dealloc {
  allocated -= bytes;
  [super dealloc];
}
@end

@interface MockDevice : NSObject
@end
@implementation MockDevice
- (NSUInteger)currentAllocatedSize { return allocated; }
- (uint64_t)recommendedMaxWorkingSetSize { return 18ull << 30; }
- (id)newIndirectCommandBufferWithDescriptor:(id)desc maxCommandCount:(NSUInteger)n options:(NSUInteger)options {
  assert(mb_icb_managed_count(n, mb_chunks) && options == MTLResourceStorageModePrivate);
  calls++;
  allocated += bytes;
  return [MockBuffer new];
}
@end

static void give(id obj) {
  assert(obj);
  if (!mb_reference(obj, false))
    [obj release];
}

static void check_eviction(MBICB key) {
  key.count = MB_ICB_STREAM_SLOTS;
  bytes = 8ull << 20;
  for (unsigned i = 0; i < MBSlotCount; i++) {
    key.kind.max_vertex_buffer_binding = i;
    give(mb_acquire(key, nil));
  }
  assert(mb_idle_bytes == MBSlotCount * bytes && atomic_load(&mb_has_buffers));
  key.kind.max_vertex_buffer_binding = MBSlotCount;
  id last = mb_acquire(key, nil);
  assert(last && mb_live_bytes == MBSlotCount * bytes && mb_idle_bytes == mb_live_bytes - bytes);
  key.kind.max_vertex_buffer_binding = 0;
  assert(!mb_take(key));
  uint64_t limit = mb_idle_limit;
  mb_reclaim(UINT64_MAX, 0, bytes + 1, true);
  assert(mb_idle_limit == limit && mb_idle_bytes == (MBSlotCount - 3) * bytes);
  key.kind.max_vertex_buffer_binding = MBSlotCount - 1;
  give(mb_take(key));
  mb_trim(0, 0);
  assert(mb_live_bytes == bytes && allocated == bytes && atomic_load(&mb_has_buffers));
  give(last);
  assert(!allocated && !mb_live_bytes && !atomic_load(&mb_has_buffers));
  give(mb_acquire(key, nil));
  assert(mb_idle_bytes == bytes);
  mb_icbs[0].idle_since -= NSEC_PER_SEC;
  mb_feedback(key.device, 1, 1.001, false, false, true);
  assert(!allocated && !mb_idle_bytes && !mb_live_bytes);
  printf("capacity=%u replaces=1 deficitEvictions=2 protectedActive=1\n", MBSlotCount);
}

@interface MockEvent : NSObject
@property uint64_t signaledValue;
@end
@implementation MockEvent
@end

@interface MockQueue : NSObject
@property unsigned waits;
@property uint64_t last;
@end
@implementation MockQueue
- (void)waitForEvent:(MockEvent *)event value:(uint64_t)value {
  assert(value && event.signaledValue >= value);
  self.waits++;
  self.last = value;
}
@end

static void API_AVAILABLE(macos(26.0)) check_handoff(MBICB key) {
  MockQueue *producer = [MockQueue new], *consumer = [MockQueue new];
  MockEvent *event = [MockEvent new], *unrelated = [MockEvent new];
  MBPin batch[8][MBSlotCount] = {0};
  key.count = MB_ICB_STREAM_SLOTS;
  bytes = 173ull << 17;
  uint64_t before = calls;
  for (unsigned i = 0; i < 8; i++) {
    id buffer = mb_acquire(key, nil);
    assert(buffer && mb_pin(buffer, i == 7 ? consumer : producer, batch[i]) == MBPinned);
    give(buffer);
    if (i != 7)
      event.signaledValue = i + 1;
  }
  assert(calls == before + 8 && mb_live_bytes == 8 * bytes && mb_pinned_bytes == mb_live_bytes);
  printf("feedbackOnly requests=8 allocations=%llu liveKiB=%llu\n", calls - before, mb_live_bytes >> 10);
  for (unsigned i = 0; i < 8; i++)
    mb_retire(batch[i], false);
  mb_trim(0, 0);
  assert(!mb_live_bytes && !allocated);
  [event release];
  event = [MockEvent new];
  before = calls;
  id first = nil;
  for (unsigned i = 0; i < 8; i++) {
    id buffer = mb_acquire(key, nil);
    if (!i)
      first = buffer;
    assert(buffer == first && !mb_take(key));
    assert(mb_pin(buffer, i == 7 ? consumer : producer, batch[i]) == MBPinned);
    give(buffer);
    assert(!mb_take(key));
    mb_gpu_done(batch[i], (id)event, i + 1);
    assert(!mb_take(key));
    if (i == 7)
      break;
    assert(mb_pin(buffer, consumer, batch[7]) == MBConflict);
    event.signaledValue = i + 1;
    mb_gpu_done(batch[i], (id)event, i + 1);
    if (!i) {
      pressure = DISPATCH_MEMORYPRESSURE_WARN;
      assert(!mb_sample(key.device) && !mb_take(key));
      pressure = DISPATCH_MEMORYPRESSURE_NORMAL;
      mb_sample(key.device);
      MBICB mismatch = key;
      mismatch.kind.max_vertex_buffer_binding++;
      assert(!mb_take(mismatch));
    }
  }
  assert(calls == before + 1 && mb_live_bytes == bytes && mb_pinned_bytes == bytes);
  assert(mb_can_submit(batch[7]));
  mb_wait((id)consumer, batch[7]);
  assert(consumer.waits == 1 && consumer.last == 7);
  for (unsigned i = 0; i < 7; ++i)
    mb_retire(batch[(i * 3) % 7], false);
  assert(!mb_take(key) && mb_live_bytes == bytes);
  mb_retire(batch[7], false);
  assert(mb_idle_bytes == bytes);
  mb_trim(0, 0);
  assert(!allocated && !mb_pinned_bytes && !mb_live_bytes);
  printf("completedBeforeFeedback=7 requests=8 allocations=1 liveKiB=%llu waits=%u\n", bytes >> 10, consumer.waits);

  id a = mb_acquire(key, nil), b = mb_acquire(key, nil);
  assert(a && b && a != b);
  assert(mb_pin(a, producer, batch[0]) == MBPinned);
  assert(mb_pin(a, producer, batch[1]) == MBPinned);
  assert(mb_pin(b, producer, batch[2]) == MBPinned);
  mb_gpu_done(batch[0], (id)event, 0);
  assert(mb_pin(a, consumer, batch[3]) == MBConflict);
  mb_gpu_done(batch[0], (id)event, 5);
  assert(!mb_take(key));
  assert(mb_pin(a, consumer, batch[3]) == MBConflict);
  unrelated.signaledValue = 6;
  mb_gpu_done(batch[1], (id)unrelated, 6);
  assert(mb_pin(a, consumer, batch[3]) == MBConflict);
  mb_retire(batch[1], false);
  mb_gpu_done(batch[2], (id)event, 7);
  assert(mb_pin(a, consumer, batch[3]) == MBPinned);
  assert(mb_pin(b, consumer, batch[3]) == MBPinned);
  mb_retire(batch[0], false);
  mb_retire(batch[2], false);
  [event release];
  mb_wait((id)consumer, batch[3]);
  assert(consumer.waits == 2 && consumer.last == 7);
  mb_retire(batch[3], false);
  assert(mb_pin(a, producer, batch[0]) == MBPinned);
  mb_gpu_done(batch[0], (id)unrelated, 6);
  assert(mb_pin(a, consumer, batch[1]) == MBPinned);
  mb_retire(batch[0], true);
  assert(!mb_can_submit(batch[1]) && mb_pin(a, consumer, batch[2]) == MBConflict);
  mb_retire(batch[1], true);
  give(a);
  give(b);
  mb_trim(0, 0);
  assert(!mb_live_bytes && !mb_idle_bytes && !mb_pinned_bytes && !allocated);
  [unrelated release];
  [producer release];
  [consumer release];
}

int main(int argc, const char **argv) {
  @autoreleasepool {
    if (argc == 2 && !strcmp(argv[1], "--gpu")) {
      if (@available(macOS 26.0, *))
        return check_gpu();
      return 77;
    }
    mb_physical = 24ull << 30;
    mb_pool = true;
    mb_limit = mb_physical / 24;
    MBICB key = {.device = (id)[MockDevice new], .count = 966656};
    assert(!mb_headroom(0, 0, available, pressure));
    assert(!mb_headroom(18ull << 30, 12ull << 30, available, pressure));
    assert(!mb_headroom(18ull << 30, 0, 3ull << 30, pressure));
    for (int round = 0; round < 3; round++) {
      id first = mb_acquire(key, nil);
      id second = mb_acquire(key, nil);
      id third = mb_acquire(key, nil);
      assert(first && second && third && mb_live_bytes == 3 * bytes);
      assert(mb_may_track(first) && mb_may_track(second) && mb_may_track(third));
#ifdef MB_P4
      id collision = first;
      do {
        collision = (id)((uintptr_t)collision + 16);
      } while (collision == second || collision == third || mb_object_bit(collision) != mb_object_bit(first));
      assert(mb_may_track(collision) && !mb_reference(collision, false));
#endif
      mb_reference(first, true);
      [first retain];
      give(first);
      assert(!mb_take(key));
      give(first);
      give(second);
      give(third);
      assert(allocated == bytes && mb_idle_bytes == bytes);
      assert(mb_may_track(first));
      MBICB mismatch = key;
      mismatch.kind.max_vertex_buffer_binding = 1;
      assert(!mb_take(mismatch));
      uint64_t before = calls;
      for (int i = 0; i < 1000; i++) {
        id current = mb_acquire(key, nil);
        assert(current == first);
        give(current);
      }
      assert(calls == before);
      id active = mb_acquire(key, nil);
      id idle = mb_acquire(key, nil);
      give(idle);
      pressure = DISPATCH_MEMORYPRESSURE_WARN;
      assert(!mb_sample(key.device) && !mb_idle_bytes && allocated == bytes);
      pressure = DISPATCH_MEMORYPRESSURE_CRITICAL;
      before = calls;
      assert(!mb_acquire(key, nil) && calls == before && allocated == bytes);
      give(active);
      pressure = DISPATCH_MEMORYPRESSURE_NORMAL;
      available = 3ull << 30;
      assert(!mb_acquire(key, nil) && calls == before && !allocated);
      available = 16ull << 30;
      give(mb_acquire(key, nil));
      assert(mb_idle_bytes == bytes);
      mb_memory_tick(pressure, clock_gettime_nsec_np(CLOCK_MONOTONIC) + 1000000001ull);
      assert(!mb_live_bytes && !mb_idle_bytes && !allocated);
      printf("round=%d consecutiveHits=1000 idleAfterThree=%llu afterExpiry=%llu\n", round + 1, bytes, allocated);
    }
    mb_chunks = true;
    for (int chunks = 0; chunks <= 1; ++chunks) {
      uint64_t floor = chunks ? 32768 : 65536;
      assert(!mb_icb_managed_count(floor - 1, chunks));
      assert(mb_icb_managed_count(floor, chunks) && mb_icb_managed_count(floor + 1, chunks));
    }
    assert(mb_chunk_room(mb_physical, 0) == (512ull << 20));
    assert(!mb_chunk_room(mb_physical, UINT64_MAX));
    assert(mb_chunk_room(12ull << 30, 0) == (256ull << 20));
    uint64_t before = calls;
    assert(!mb_acquire(key, nil) && calls == before);
    MBICB indexed = key;
    indexed.kind.type = WMTIndirectCommandTypeDrawIndexed;
    indexed.count = 98304;
    bytes = 65ull << 20;
    give(mb_acquire(indexed, nil));
    available = 4ull << 30;
    uint64_t created = calls;
    id reused = mb_acquire(indexed, nil);
    assert(reused && calls == created);
    assert(!mb_acquire(indexed, nil) && calls == created);
    give(reused);
    mb_trim(0, clock_gettime_nsec_np(CLOCK_MONOTONIC));
    assert(!allocated);
    available = 16ull << 30;
    before = calls;
    key.count = MB_ICB_MIN_SLOTS;
    id queue = [NSObject new], other = [NSObject new];
    MBPin pins[MBSlotCount] = {0};
    MBPin secondPins[MBSlotCount] = {0};
    bytes = 43ull << 20;
    id tracked = mb_acquire(key, nil);
    assert(mb_pin(tracked, queue, pins) == MBPinned);
    assert(mb_pin(tracked, queue, pins) == MBPinned);
    assert(mb_pin(tracked, other, secondPins) == MBConflict);
    assert(mb_pin(tracked, queue, secondPins) == MBPinned);
    assert(mb_icbs[0].pending == 2 && mb_pinned_bytes == bytes);
    give(tracked);
    mb_retire(secondPins, false);
    mb_retire(secondPins, true);
    assert(!mb_take(key) && mb_icbs[0].pending == 1 && mb_pinned_bytes == bytes);
    mb_retire(pins, false);
    assert(mb_take(key) == tracked);
    assert(mb_pin(tracked, other, pins) == MBPinned);
    mb_retire(pins, true);
    assert(mb_pin(tracked, queue, secondPins) == MBConflict);
    give(tracked);
    assert(!mb_live_bytes && !mb_idle_bytes && !allocated);
    key.count = 131072;
    bytes = 173ull << 19;
    MBPin submissions[8][MBSlotCount] = {0};
    unsigned admitted = 0;
    before = calls;
    for (unsigned i = 0; i < 8; ++i) {
      id buffer = mb_acquire(key, nil);
      if (!buffer)
        continue;
      assert(mb_pin(buffer, queue, submissions[i]) == MBPinned);
      give(buffer);
      ++admitted;
      assert(allocated == admitted * bytes && !mb_idle_bytes);
    }
    assert(calls - before == admitted && admitted == 4 && allocated == (346ull << 20));
    assert(mb_pinned_bytes == allocated && mb_pinned_peak == allocated);
    printf("attempts=8 pending=%u liveMiB=%llu\n", admitted, allocated >> 20);
    pressure = DISPATCH_MEMORYPRESSURE_WARN;
    assert(!mb_sample(key.device) && !mb_take(key) && allocated == admitted * bytes);
    for (unsigned i = 8; i-- > 0;)
      mb_retire(submissions[i], false);
    assert(!allocated && !mb_idle_bytes && !mb_live_bytes && !mb_pinned_bytes);
    pressure = DISPATCH_MEMORYPRESSURE_NORMAL;
    bytes = 513ull << 20;
    assert(!mb_acquire(key, nil) && !allocated && !mb_live_bytes);
    bytes = 43ull << 20;
    id held = mb_acquire(key, nil);
    assert(mb_pin(held, queue, pins) == MBPinned);
    mb_retire(pins, false);
    assert(!mb_take(key));
    give(held);
    assert(mb_take(key) == held);
    give(held);
    mb_trim(0, 0);
    assert(!mb_live_bytes && !allocated);
    if (@available(macOS 26.0, *))
      check_handoff(key);
    check_eviction(key);
    [queue release];
    [other release];
    [key.device release];
  }
  return 0;
}
