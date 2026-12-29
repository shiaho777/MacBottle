#include <stddef.h>

typedef struct {
  uint64_t registry;
  struct WMTTextureInfo key;
  MTLSizeAndAlign result;
} MBTextureLayout;

typedef struct {
  uint64_t registry, length;
  MTLResourceOptions options;
  MTLSizeAndAlign result;
} MBBufferLayout;

static inline uint64_t mb_layout_registry(id<MTLDevice> device) {
#ifdef MB_LAYOUT_CONTROL
  return 0;
#else
  return mb_chunks ? device.registryID : 0;
#endif
}

static MTLSizeAndAlign mb_texture_layout(id<MTLDevice> device, struct WMTTextureInfo *info) {
  static _Thread_local MBTextureLayout cache[16];
  uint64_t registry = mb_layout_registry(device);
  unsigned slot = (info->width / 64 + info->height / 16 + info->pixel_format + info->usage + info->mipmap_level_count) % 16;
  MBTextureLayout *entry = &cache[slot];
  const size_t length = offsetof(struct WMTTextureInfo, mach_port);
#ifdef MB_P4
  static _Thread_local MBTextureLayout alternate[16];
  static _Thread_local unsigned char recent[16];
  if (recent[slot])
    entry = &alternate[slot];
  if (registry && (entry->registry != registry || memcmp(&entry->key, info, length))) {
    recent[slot] ^= 1;
    entry = recent[slot] ? &alternate[slot] : &cache[slot];
  }
#endif
  if (registry && entry->registry == registry && !memcmp(&entry->key, info, length)) {
    if (mb_trace_gpu)
      atomic_fetch_add_explicit(&mb_layout_hits[0], 1, memory_order_relaxed);
    return entry->result;
  }
  MTLTextureDescriptor *desc = [MTLTextureDescriptor new];
  fill_texture_descriptor(desc, info);
  MTLSizeAndAlign result = [device heapTextureSizeAndAlignWithDescriptor:desc];
  [desc release];
  if (registry && result.align && result.size) {
    memcpy(&entry->key, info, length);
    entry->result = result;
    entry->registry = registry;
  }
  if (mb_trace_gpu)
    atomic_fetch_add_explicit(&mb_layout_misses[0], 1, memory_order_relaxed);
  return result;
}

static MTLSizeAndAlign mb_buffer_layout(id<MTLDevice> device, uint64_t length, MTLResourceOptions options) {
  static _Thread_local MBBufferLayout cache[16];
  uint64_t registry = mb_layout_registry(device);
  MBBufferLayout *entry = &cache[(length ^ (length >> 8) ^ (length >> 16)) % 16];
#ifdef MB_P4
  static _Thread_local MBBufferLayout alternate[16];
  static _Thread_local unsigned char recent[16];
  size_t slot = entry - cache;
  if (recent[slot])
    entry = &alternate[slot];
  if (registry && (entry->registry != registry || entry->length != length || entry->options != options)) {
    recent[slot] ^= 1;
    entry = recent[slot] ? &alternate[slot] : &cache[slot];
  }
#endif
  if (registry && entry->registry == registry && entry->length == length && entry->options == options) {
    if (mb_trace_gpu)
      atomic_fetch_add_explicit(&mb_layout_hits[1], 1, memory_order_relaxed);
    return entry->result;
  }
  MTLSizeAndAlign result = [device heapBufferSizeAndAlignWithLength:length options:options];
  if (registry && result.align && result.size)
    *entry = (MBBufferLayout){registry, length, options, result};
  if (mb_trace_gpu)
    atomic_fetch_add_explicit(&mb_layout_misses[1], 1, memory_order_relaxed);
  return result;
}
