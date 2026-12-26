#import <objc/runtime.h>

typedef enum {
  MBBuffer, MBTexture, MBHeap, MBMapped, MBPlacedBuffer, MBPlacedTexture, MBTextureView, MBScratch, MBResourceCount
} MBResourceKind;

static const char *const mb_kind[] = {"buffer", "texture", "heap", "mapped", "placedBuffer", "placedTexture",
                                     "view", "scratch"};
static os_unfair_lock mb_resource_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t mb_created[MBResourceCount], mb_live_resource_bytes[MBResourceCount], mb_high[MBResourceCount];
static uint64_t mb_resource_id;
static _Atomic uint64_t mb_layout_hits[2], mb_layout_misses[2];
static char mb_resource_key;

@interface MBMullionAllocation : NSObject {
@public
  uint64_t number, bytes;
  MBResourceKind kind;
  uint64_t blits[4];
}
@end

@implementation MBMullionAllocation
- (void)dealloc {
  os_unfair_lock_lock(&mb_resource_lock);
  mb_live_resource_bytes[kind] -= bytes;
  os_unfair_lock_unlock(&mb_resource_lock);
  if (bytes >= 1048576)
    fprintf(stderr, "MacBottle release pid=%d timeNs=%llu id=%llu\n", getpid(),
            clock_gettime_nsec_np(CLOCK_MONOTONIC), number);
  [super dealloc];
}
@end

static void mb_resource(id object, MBResourceKind category, id parent, uint64_t offset,
                        MTLTextureDescriptor *desc) {
  if (!mb_trace_gpu || !object || object == parent)
    return;
  MBMullionAllocation *record = [MBMullionAllocation new];
  record->kind = category;
  uint64_t size = category == MBHeap ? [(id<MTLHeap>)object size] : [(id<MTLResource>)object allocatedSize];
  record->bytes = size;
  os_unfair_lock_lock(&mb_resource_lock);
  record->number = ++mb_resource_id;
  mb_created[category]++;
  mb_live_resource_bytes[category] += size;
  mb_high[category] = MAX(mb_high[category], mb_live_resource_bytes[category]);
  os_unfair_lock_unlock(&mb_resource_lock);
  objc_setAssociatedObject(object, &mb_resource_key, record, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
  if (size >= 1048576) {
    MBMullionAllocation *owner = parent ? objc_getAssociatedObject(parent, &mb_resource_key) : nil;
    uint32_t key = category == MBBuffer ? (uint32_t)(([(id<MTLBuffer>)object gpuAddress] * 11400714819323198485ull) >> 32) | 1u : 0;
    fprintf(stderr, "MacBottle alloc pid=%d timeNs=%llu id=%llu kind=%s bytes=%llu parent=%llu offset=%llu "
                    "storage=%lu type=%lu width=%lu height=%lu depth=%lu layers=%lu mips=%lu samples=%lu "
                    "format=%lu usage=%lu key=%u cache=%lu metal=%llu\n",
            getpid(), clock_gettime_nsec_np(CLOCK_MONOTONIC), record->number, mb_kind[category], size,
            owner ? owner->number : 0ull, offset, (unsigned long)[object storageMode],
            (unsigned long)(category == MBHeap ? [(id<MTLHeap>)object type] : desc.textureType),
            desc.width, desc.height, desc.depth, desc.arrayLength, desc.mipmapLevelCount, desc.sampleCount,
            (unsigned long)desc.pixelFormat, (unsigned long)desc.usage, key,
            (unsigned long)[object cpuCacheMode], (uint64_t)[[object device] currentAllocatedSize]);
  }
  [record release];
}

static inline void mb_blit(id buffer, id other, uint64_t offset, uint64_t span, unsigned operation) {
  if (!mb_trace_gpu)
    return;
  MBMullionAllocation *record = objc_getAssociatedObject(buffer, &mb_resource_key);
  if (!record || record->kind != MBBuffer || record->bytes < (16ull << 20))
    return;
  os_unfair_lock_lock(&mb_resource_lock);
  uint64_t count = ++record->blits[operation];
  os_unfair_lock_unlock(&mb_resource_lock);
  if (count > 128 && (count & (count - 1)))
    return;
  MBMullionAllocation *peer = objc_getAssociatedObject(other, &mb_resource_key);
  fprintf(stderr, "MacBottle blit pid=%d timeNs=%llu id=%llu peer=%llu op=%u count=%llu offset=%llu span=%llu\n",
          getpid(), clock_gettime_nsec_np(CLOCK_MONOTONIC), record->number, peer ? peer->number : 0ull,
          operation, count, offset, span);
}

static void mb_resource_sample(uint64_t now, uint64_t metal) {
  char fields[1024];
  size_t used = 0;
  os_unfair_lock_lock(&mb_resource_lock);
  for (unsigned i = 0; i < MBResourceCount; i++) {
    int n = snprintf(fields + used, sizeof(fields) - used, " %s=%llu,%llu,%llu", mb_kind[i],
                     mb_live_resource_bytes[i], mb_high[i], mb_created[i]);
    if (n < 0 || (size_t)n >= sizeof(fields) - used) {
      os_unfair_lock_unlock(&mb_resource_lock);
      return;
    }
    used += n;
  }
  os_unfair_lock_unlock(&mb_resource_lock);
  fprintf(stderr, "MacBottle resources pid=%d timeNs=%llu metal=%llu%s textureLayout=%llu,%llu bufferLayout=%llu,%llu\n",
          getpid(), now, metal, fields, atomic_load(&mb_layout_hits[0]), atomic_load(&mb_layout_misses[0]),
          atomic_load(&mb_layout_hits[1]), atomic_load(&mb_layout_misses[1]));
}
