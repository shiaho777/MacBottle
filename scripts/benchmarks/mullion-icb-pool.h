#include "mullion-icb-policy.h"

typedef struct MBPin {
  id buffer, queue;
  id<MTLSharedEvent> completed, wait;
  uint64_t value, wait_value;
  struct MBPin *next;
} MBPin;

typedef struct {
  id<MTLIndirectCommandBuffer> buffer;
  struct WMTIndirectCommandBufferInfo kind;
  id<MTLDevice> device;
  uint64_t count, bytes, owners, idle_since;
  MBPin *pins;
  uint64_t pending;
  bool failed;
} MBICB;

enum { MBSlotCount = 16 };
static MBICB mb_icbs[MBSlotCount];
static os_unfair_lock mb_lock = OS_UNFAIR_LOCK_INIT;
static pthread_mutex_t mb_creation = PTHREAD_MUTEX_INITIALIZER;
static bool mb_pool, mb_chunks;
static uint64_t mb_idle_bytes, mb_live_bytes, mb_idle_limit, mb_limit, mb_physical;
static uint64_t mb_pinned_bytes, mb_pinned_peak;
static _Atomic bool mb_has_buffers;
static _Atomic int mb_pressure;
static _Atomic uint64_t mb_next_check;

#ifdef MB_P4
static _Atomic uint64_t mb_candidates;

static inline uint64_t mb_object_bit(id object) {
  return 1ull << (((uintptr_t)object * 0x9e3779b97f4a7c15ull) >> 58);
}
#endif

static void mb_publish_pool(void) {
#ifdef MB_P4
  uint64_t bits = 0;
  for (size_t i = 0; i < MBSlotCount; ++i)
    if (mb_icbs[i].buffer)
      bits |= mb_object_bit(mb_icbs[i].buffer);
  atomic_store_explicit(&mb_candidates, bits, memory_order_release);
#endif
  atomic_store_explicit(&mb_has_buffers, mb_live_bytes != 0, memory_order_release);
}

static inline bool mb_may_track(id object) {
#ifdef MB_P4
  return (atomic_load_explicit(&mb_candidates, memory_order_acquire) & mb_object_bit(object)) != 0;
#else
  return atomic_load_explicit(&mb_has_buffers, memory_order_acquire);
#endif
}

__attribute__((constructor)) static void mb_enable_pool(void) {
  const char *flag = getenv("MACBOTTLE_MULLION_ICB_POOL");
  const char *icb = getenv("MACBOTTLE_MULLION_ICB");
  if (!icb || strcmp(icb, "1"))
    return;
  mb_pool = flag && !strcmp(flag, "1");
  const char *chunks = getenv("MACBOTTLE_MULLION_ICB_CHUNKS");
  mb_chunks = mb_pool && chunks && !strcmp(chunks, "1");
  mb_physical = [NSProcessInfo processInfo].physicalMemory;
  mb_limit = mb_pool ? MIN(mb_physical / 24, 1024ull << 20) : 0;
  if (mb_chunks)
    mb_limit = MIN(mb_limit, mb_chunk_room(mb_physical, 0));
  fprintf(stderr, "MacBottle Mullion ICB v3 mode=%s idleLimit=%llu\n", mb_pool ? "pool" : "compat", mb_limit);
}

typedef enum { MBUnmanaged, MBPinned, MBConflict } MBPinResult;

static bool mb_handoff(MBICB *slot, id queue, MBPin *target) {
  for (MBPin *pin = slot->pins; pin; pin = pin->next) {
    if (pin->queue == queue)
      continue;
    if (!pin->completed || (target->wait && target->wait != pin->completed))
      return false;
    target->wait = pin->completed;
    target->wait_value = MAX(target->wait_value, pin->value);
  }
  return true;
}

static void mb_gpu_done(MBPin *pins, id<MTLSharedEvent> event, uint64_t value) {
  if (!mb_chunks || !value || event.signaledValue < value)
    return;
  os_unfair_lock_lock(&mb_lock);
  for (size_t i = 0; i < MBSlotCount; i++) {
    if (pins[i].buffer && !pins[i].completed) {
      pins[i].completed = event;
      pins[i].value = value;
    }
  }
  os_unfair_lock_unlock(&mb_lock);
}

static bool mb_can_submit(MBPin *pins) {
  if (!mb_chunks)
    return true;
  bool valid = true;
  os_unfair_lock_lock(&mb_lock);
  for (size_t i = 0; i < MBSlotCount; i++)
    if (pins[i].buffer && mb_icbs[i].failed)
      valid = false;
  os_unfair_lock_unlock(&mb_lock);
  return valid;
}

static void API_AVAILABLE(macos(26.0)) mb_wait(id<MTL4CommandQueue> queue, MBPin *pins) {
  if (!mb_chunks)
    return;
  for (size_t i = 0; i < MBSlotCount; i++) {
    if (!pins[i].wait)
      continue;
    uint64_t value = pins[i].wait_value;
    bool first = true;
    for (size_t j = 0; j < MBSlotCount; j++)
      if (pins[j].wait == pins[i].wait) {
        first &= j >= i;
        value = MAX(value, pins[j].wait_value);
      }
    if (first) {
      [queue waitForEvent:pins[i].wait value:value];
      static _Atomic uint64_t waits;
      uint64_t count = atomic_fetch_add_explicit(&waits, 1, memory_order_relaxed) + 1;
      if (!(count & (count - 1)))
        fprintf(stderr, "MacBottle ICB event waits=%llu\n", count);
    }
  }
}

static MBPinResult mb_pin(id obj, id queue, MBPin *pins) {
  if (!mb_chunks || !obj || !mb_may_track(obj))
    return MBUnmanaged;
  MBPinResult result = MBUnmanaged;
  uint64_t peak = 0;
  os_unfair_lock_lock(&mb_lock);
  for (size_t i = 0; i < MBSlotCount; i++) {
    MBICB *slot = &mb_icbs[i];
    if (slot->buffer != obj)
      continue;
    MBPin pin = {.queue = queue};
    if (!queue || !slot->owners || slot->failed ||
        (pins[i].buffer ? pins[i].queue != queue : !mb_handoff(slot, queue, &pin))) {
      result = MBConflict;
      break;
    }
    if (!pins[i].buffer) {
      if (!slot->pending) {
        mb_pinned_bytes += slot->bytes;
        if (mb_pinned_bytes > mb_pinned_peak)
          peak = mb_pinned_peak = mb_pinned_bytes;
      }
      pin.buffer = [obj retain];
      [pin.wait retain];
      pin.next = slot->pins;
      pins[i] = pin;
      slot->pins = &pins[i];
      slot->pending++;
      slot->owners++;
    }
    result = MBPinned;
    break;
  }
  os_unfair_lock_unlock(&mb_lock);
  if (peak)
    fprintf(stderr, "MacBottle ICB peak pinned=%llu limit=%llu\n", peak, mb_chunk_room(mb_physical, 0));
  return result;
}

static bool mb_reference(id obj, bool take) {
  if (!mb_pool || !obj || !mb_may_track(obj))
    return false;
  bool kept = false;
  uint64_t peak = 0;
  os_unfair_lock_lock(&mb_lock);
  for (size_t i = 0; i < MBSlotCount; i++) {
    MBICB *slot = &mb_icbs[i];
    if (slot->buffer != obj || !slot->owners)
      continue;
    if (take) {
      slot->owners++;
    } else if (!--slot->owners) {
      bool duplicate = false;
      if (mb_chunks)
        for (size_t j = 0; j < MBSlotCount; j++) {
          MBICB *other = &mb_icbs[j];
          if (j != i && other->buffer && !other->owners && other->device == slot->device &&
              other->count == slot->count && !memcmp(&other->kind, &slot->kind, sizeof(slot->kind)))
            duplicate = true;
        }
      if (!slot->failed && !duplicate && atomic_load(&mb_pressure) == DISPATCH_MEMORYPRESSURE_NORMAL &&
          mb_idle_bytes < mb_idle_limit && slot->bytes <= mb_idle_limit - mb_idle_bytes) {
        slot->idle_since = clock_gettime_nsec_np(CLOCK_MONOTONIC);
        mb_idle_bytes += slot->bytes;
        static uint64_t idle_peak;
        if (mb_idle_bytes > idle_peak)
          peak = idle_peak = mb_idle_bytes;
        kept = true;
      } else {
        mb_live_bytes -= slot->bytes;
        *slot = (MBICB){0};
        mb_publish_pool();
      }
    }
    break;
  }
  os_unfair_lock_unlock(&mb_lock);
  if (peak)
    fprintf(stderr, "MacBottle ICB peak idle=%llu\n", peak);
  return kept;
}

static void mb_retire(MBPin *pins, bool failed) {
  if (!mb_chunks)
    return;
  MBPin released[MBSlotCount];
  size_t count = 0;
  os_unfair_lock_lock(&mb_lock);
  for (size_t i = 0; i < MBSlotCount; i++) {
    if (!pins[i].buffer)
      continue;
    MBICB *slot = &mb_icbs[i];
    MBPin **link = &slot->pins;
    while (*link != &pins[i])
      link = &(*link)->next;
    *link = pins[i].next;
    slot->failed |= failed;
    if (!--slot->pending)
      mb_pinned_bytes -= slot->bytes;
    released[count++] = pins[i];
    pins[i] = (MBPin){0};
  }
  os_unfair_lock_unlock(&mb_lock);
  if (failed && count)
    fprintf(stderr, "MacBottle ICB submission discarded\n");
  for (size_t i = 0; i < count; i++) {
    [released[i].wait release];
    if (!mb_reference(released[i].buffer, false))
      [released[i].buffer release];
  }
}

static void mb_reclaim(uint64_t budget, uint64_t now, uint64_t deficit, bool need_slot) {
  id dropped[MBSlotCount];
  unsigned count = 0;
  os_unfair_lock_lock(&mb_lock);
  if (budget == UINT64_MAX)
    budget = mb_idle_limit;
  else
    mb_idle_limit = budget;
  if (atomic_load(&mb_pressure) != DISPATCH_MEMORYPRESSURE_NORMAL)
    mb_idle_limit = budget = 0;
  uint64_t target = MIN(budget, mb_idle_bytes - MIN(mb_idle_bytes, deficit));
  if (need_slot)
    for (size_t i = 0; i < MBSlotCount; i++)
      if (!mb_icbs[i].buffer)
        need_slot = false;
  while (mb_idle_bytes) {
    MBICB *oldest = NULL;
    for (size_t i = 0; i < MBSlotCount; i++) {
      MBICB *slot = &mb_icbs[i];
      if (slot->buffer && !slot->owners && (!oldest || slot->idle_since < oldest->idle_since))
        oldest = slot;
    }
    if (!oldest || (!need_slot && mb_idle_bytes <= target && now < oldest->idle_since + 1000000000ull))
      break;
    need_slot = false;
    mb_idle_bytes -= oldest->bytes;
    mb_live_bytes -= oldest->bytes;
    dropped[count++] = oldest->buffer;
    *oldest = (MBICB){0};
  }
  if (count)
    mb_publish_pool();
  os_unfair_lock_unlock(&mb_lock);
  for (unsigned i = 0; i < count; i++)
    [dropped[i] release];
}

static void mb_trim(uint64_t budget, uint64_t now) {
  mb_reclaim(budget, now, 0, false);
}

static uint64_t mb_headroom(uint64_t recommended, uint64_t allocated, uint64_t available, int pressure) {
  return mb_icb_room(mb_physical, recommended, allocated, available, pressure);
}

static void mb_memory_tick(int level, uint64_t now) {
  int previous = atomic_exchange(&mb_pressure, level);
  mb_trim(UINT64_MAX, now);
  if (previous != level)
    atomic_store(&mb_next_check, 0);
  if (previous != level) {
    const char *state = level == DISPATCH_MEMORYPRESSURE_NORMAL ? "normal" :
                        level == DISPATCH_MEMORYPRESSURE_WARN ? "trim" : "paused";
    fprintf(stderr, "MacBottle ICB pool pressure=%s\n", state);
  }
}

static uint64_t mb_sample_for(id<MTLDevice> device, uint64_t requested) {
  struct unixcall_get_memory_state state = {0};
  _WMTGetMemoryState(&state);
  uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
  uint64_t metal = device.currentAllocatedSize;
  uint64_t room = mb_headroom(device.recommendedMaxWorkingSetSize, metal, state.ret_available, state.ret_pressure);
  mb_trim(MIN(mb_limit, room / 3), now);
  task_vm_info_data_t task = {0};
  mach_msg_type_number_t length = TASK_VM_INFO_COUNT;
  uint64_t footprint = 0;
  if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&task, &length) == KERN_SUCCESS)
    footprint = MAX(task.phys_footprint, task.ledger_phys_footprint_peak);
  static uint64_t process_peak, metal_peak;
  os_unfair_lock_lock(&mb_lock);
  bool changed = footprint > process_peak || metal > metal_peak;
  footprint = process_peak = MAX(footprint, process_peak);
  metal = metal_peak = MAX(metal, metal_peak);
  os_unfair_lock_unlock(&mb_lock);
  if (changed)
    fprintf(stderr, "MacBottle ICB peak footprint=%llu metal=%llu\n", footprint, metal);
  if (requested && requested > mb_chunk_capacity(state.ret_pressure, state.ret_available))
    return 0;
  return room;
}

static uint64_t mb_sample(id<MTLDevice> device) {
  return mb_sample_for(device, 0);
}

static void mb_note_active(void) {
  static uint64_t high;
  os_unfair_lock_lock(&mb_lock);
  uint64_t live = mb_live_bytes, idle = mb_idle_bytes, active = live - idle;
  bool changed = active > high;
  unsigned blocks = 0;
  if (changed) {
    high = active;
    for (size_t i = 0; i < MBSlotCount; i++)
      blocks += mb_icbs[i].owners != 0;
  }
  os_unfair_lock_unlock(&mb_lock);
  if (changed)
    fprintf(stderr, "MacBottle ICB peak active=%llu blocks=%u live=%llu idle=%llu\n", active, blocks, live, idle);
}

static id<MTLIndirectCommandBuffer> mb_take(MBICB key) {
  id<MTLIndirectCommandBuffer> result = nil;
  bool handoff = false;
  os_unfair_lock_lock(&mb_lock);
  for (size_t i = 0; i < MBSlotCount; i++) {
    MBICB *slot = &mb_icbs[i];
    if (atomic_load(&mb_pressure) == DISPATCH_MEMORYPRESSURE_NORMAL &&
        slot->buffer && !slot->failed && slot->owners == slot->pending &&
        slot->device == key.device && slot->count == key.count &&
        !memcmp(&slot->kind, &key.kind, sizeof(key.kind))) {
      if (slot->pending) {
        MBPin dependency = {0};
        if (!mb_handoff(slot, nil, &dependency))
          continue;
        handoff = true;
        [slot->buffer retain];
      } else {
        mb_idle_bytes -= slot->bytes;
      }
      slot->owners++;
      result = slot->buffer;
      break;
    }
  }
  os_unfair_lock_unlock(&mb_lock);
  if (result) {
    mb_note_active();
    if (handoff) {
      static _Atomic uint64_t reuses;
      uint64_t count = atomic_fetch_add_explicit(&reuses, 1, memory_order_relaxed) + 1;
      if (!(count & (count - 1)))
        fprintf(stderr, "MacBottle ICB event reuses=%llu commands=%llu\n", count, key.count);
    }
    static _Atomic uint64_t hits;
    uint64_t count = atomic_fetch_add_explicit(&hits, 1, memory_order_relaxed) + 1;
    if (!(count & (count - 1)))
      fprintf(stderr, "MacBottle ICB pool hits=%llu commands=%llu\n", count, key.count);
  }
  return result;
}

static uint64_t mb_admission_room(MBICB key) {
  bool indexed = mb_chunks && key.kind.type == WMTIndirectCommandTypeDrawIndexed;
  uint64_t room = mb_sample_for(key.device, indexed ? key.count : 0);
  if (mb_chunks) {
    os_unfair_lock_lock(&mb_lock);
    uint64_t remaining = mb_chunk_room(mb_physical, mb_live_bytes);
    os_unfair_lock_unlock(&mb_lock);
    room = MIN(room, remaining);
  }
  return room;
}

static id<MTLIndirectCommandBuffer> mb_acquire(MBICB key, MTLIndirectCommandBufferDescriptor *desc) {
  key.kind.padding = 0;
  key.kind.padding_bits = 0;
  key.kind.gpu_resource_id = 0;
  uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
  uint64_t next = atomic_load(&mb_next_check);
  if (now >= next && atomic_compare_exchange_strong(&mb_next_check, &next, now + 250000000ull))
    mb_sample(key.device);
  id<MTLIndirectCommandBuffer> result = mb_take(key);
  if (result)
    return result;
  pthread_mutex_lock(&mb_creation);
  result = mb_take(key);
  if (!result) {
    uint64_t room = mb_admission_room(key);
    uint64_t per_slot = mb_chunks ? 1536 : 1024;
    uint64_t estimate = key.count > UINT64_MAX / per_slot ? UINT64_MAX : key.count * per_slot;
    os_unfair_lock_lock(&mb_lock);
    uint64_t idle_before = mb_idle_bytes;
    os_unfair_lock_unlock(&mb_lock);
    if (idle_before) {
      mb_reclaim(UINT64_MAX, now, estimate > room ? estimate - room : 0, true);
      room = mb_admission_room(key);
    }
    os_unfair_lock_lock(&mb_lock);
    bool vacant = false;
    for (size_t i = 0; i < MBSlotCount; i++)
      vacant |= !mb_icbs[i].buffer;
    os_unfair_lock_unlock(&mb_lock);
    if (vacant && estimate <= room && atomic_load(&mb_pressure) == DISPATCH_MEMORYPRESSURE_NORMAL) {
      key.buffer = [key.device newIndirectCommandBufferWithDescriptor:desc maxCommandCount:key.count
                                                             options:MTLResourceStorageModePrivate];
      key.bytes = key.buffer.allocatedSize;
      key.owners = 1;
      if (key.bytes && key.bytes <= room && atomic_load(&mb_pressure) == DISPATCH_MEMORYPRESSURE_NORMAL) {
        os_unfair_lock_lock(&mb_lock);
        for (size_t i = 0; i < MBSlotCount; i++) {
          if (!mb_icbs[i].buffer && atomic_load(&mb_pressure) == DISPATCH_MEMORYPRESSURE_NORMAL &&
              (!mb_chunks || key.bytes <= mb_chunk_room(mb_physical, mb_live_bytes))) {
            mb_icbs[i] = key;
            mb_live_bytes += key.bytes;
            mb_publish_pool();
            result = key.buffer;
            break;
          }
        }
        uint64_t live = mb_live_bytes, idle = mb_idle_bytes;
        os_unfair_lock_unlock(&mb_lock);
        mb_note_active();
        static uint64_t allocations, peak;
        if (result)
          allocations++;
        if (result && (live > peak || !(allocations & (allocations - 1)))) {
          peak = MAX(peak, live);
          fprintf(stderr, "MacBottle ICB pool allocations=%llu bytes=%llu live=%llu idle=%llu\n",
                  allocations, key.bytes, live, idle);
        }
      }
      if (!result)
        [key.buffer release];
      mb_sample(key.device);
    }
    if (!result)
      fprintf(stderr, "MacBottle ICB budget denied commands=%llu headroom=%llu\n", key.count, room);
  }
  pthread_mutex_unlock(&mb_creation);
  return result;
}
