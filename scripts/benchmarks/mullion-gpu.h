static bool mb_trace_gpu;
#include "mullion-resources.h"
static _Atomic uint64_t mb_next_sweep;

__attribute__((constructor)) static void mb_enable_trace(void) {
  const char *flag = getenv("MACBOTTLE_MULLION_GPU_TRACE");
  mb_trace_gpu = flag && !strcmp(flag, "1");
}

static void mb_feedback(id<MTLDevice> device, double start, double end, bool failed, bool icb, bool metal4) {
  uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
  uint64_t next = atomic_load_explicit(&mb_next_sweep, memory_order_relaxed);
  if (device && mb_chunks && atomic_load_explicit(&mb_has_buffers, memory_order_relaxed) &&
      now >= next && atomic_compare_exchange_strong(&mb_next_sweep, &next, now + 250000000ull))
    mb_trim(UINT64_MAX, now);
  if (!mb_trace_gpu)
    return;
  static os_unfair_lock stats_lock = OS_UNFAIR_LOCK_INIT;
  static uint64_t last, total, valid, invalid, errors, longest, used, modern;
  os_unfair_lock_lock(&stats_lock);
  if (device) {
    errors += failed;
    used += icb;
    modern += metal4;
    if (!failed && start > 0 && end > start && end - start >= 1e-9 && end - start < 3600) {
      uint64_t ns = (end - start) * NSEC_PER_SEC;
      total += ns;
      longest = MAX(longest, ns);
      valid++;
    } else {
      invalid++;
    }
  }
  if ((!valid && !invalid) || (device && !failed && now < last + 250000000ull)) {
    os_unfair_lock_unlock(&stats_lock);
    return;
  }
  uint64_t samples = valid, skipped = invalid, failures = errors, ns = total, peak = longest;
  uint64_t managed = used, m4 = modern;
  total = valid = invalid = errors = longest = used = modern = 0;
  last = now;
  os_unfair_lock_unlock(&stats_lock);
  os_unfair_lock_lock(&mb_lock);
  uint64_t live = mb_live_bytes, idle = mb_idle_bytes, pinned = mb_pinned_bytes;
  os_unfair_lock_unlock(&mb_lock);
  task_vm_info_data_t task = {0};
  mach_msg_type_number_t length = TASK_VM_INFO_COUNT;
  uint64_t footprint = 0, peak_footprint = 0;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&task, &length) == KERN_SUCCESS) {
    footprint = task.phys_footprint;
    if (length >= TASK_VM_INFO_REV3_COUNT && task.ledger_phys_footprint_peak > 0)
      peak_footprint = task.ledger_phys_footprint_peak;
  }
  uint64_t metal = device.currentAllocatedSize;
  if (device)
    mb_resource_sample(now, metal);
  fprintf(stderr, "MacBottle GPU timeNs=%llu pid=%d samples=%llu invalid=%llu errors=%llu gpuNs=%llu maxNs=%llu "
                  "icb=%llu metal4=%llu live=%llu active=%llu idle=%llu pinned=%llu metal=%llu footprint=%llu peakFootprint=%llu\n",
          now, getpid(), samples, skipped, failures, ns, peak, managed, m4, live, live - idle, idle, pinned,
          metal, footprint, peak_footprint);
}

__attribute__((destructor)) static void mb_flush_trace(void) {
  if (mb_trace_gpu)
    mb_feedback(nil, 0, 0, false, false, false);
}

static void mb_track_buffer(id<MTLCommandBuffer> commands) {
  if (!mb_trace_gpu && (!mb_chunks || !atomic_load_explicit(&mb_has_buffers, memory_order_relaxed)))
    return;
  [commands addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
    mb_feedback(buffer.device, buffer.GPUStartTime, buffer.GPUEndTime, buffer.status == MTLCommandBufferStatusError,
                false, false);
  }];
}
