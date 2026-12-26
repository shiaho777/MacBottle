enum { MBMaxPasses = 128, MBMaxSources = 32 };
enum { MBRender = 1, MBIndirect = 2, MBDispatch = 4, MBCopy = 8, MBResolve = 16 };

typedef struct {
  uint64_t source, buffer, texture, copies;
} MBTransfer;

typedef struct {
  id<MTL4CounterHeap> heap;
  uint64_t frequency;
  unsigned count, flags, types[MBMaxPasses];
  bool overflow;
} MBPasses;

typedef struct {
  MBPasses *passes;
  MBTransfer transfers[MBMaxSources];
  unsigned used;
  uint64_t frame;
} MBSubmission;

static _Atomic uint64_t mb_frame;

static void mb_stage_begin(MBSubmission *s, id<MTLDevice> device, id<MTL4CommandBuffer> buffer) {
  if (!mb_trace_gpu || atomic_load(&mb_frame) % 31 != 7)
    return;
  MBPasses *p = calloc(1, sizeof(*p));
  if (!p)
    return;
  MTL4CounterHeapDescriptor *desc = [MTL4CounterHeapDescriptor new];
  desc.type = MTL4CounterHeapTypeTimestamp;
  desc.count = MBMaxPasses + 1;
  NSError *error = nil;
  p->heap = [device newCounterHeapWithDescriptor:desc error:&error];
  [desc release];
  p->frequency = device.queryTimestampFrequency;
  if (!p->heap || !p->frequency) {
    [p->heap release];
    free(p);
    return;
  }
  s->passes = p;
  [p->heap invalidateCounterRange:NSMakeRange(0, MBMaxPasses + 1)];
  [buffer writeTimestampIntoHeap:p->heap atIndex:0];
}

static inline void mb_stage_tag(MBSubmission *s, unsigned flag) {
  if (s->passes)
    s->passes->flags |= flag;
}

static void mb_stage_end(MBSubmission *s, id<MTL4CommandBuffer> buffer, unsigned flags) {
  MBPasses *p = s->passes;
  if (!p)
    return;
  if (p->count == MBMaxPasses) {
    p->overflow = true;
    return;
  }
  p->types[p->count++] = flags | p->flags;
  p->flags = 0;
  [buffer writeTimestampIntoHeap:p->heap atIndex:p->count];
}

static void mb_transfer(MBSubmission *s, id source, id destination, uint64_t offset, uint64_t size, bool texture) {
  if (!mb_trace_gpu)
    return;
  MBMullionAllocation *record = source ? objc_getAssociatedObject(source, &mb_resource_key) : nil;
  MBMullionAllocation *dest = destination ? objc_getAssociatedObject(destination, &mb_resource_key) : nil;
  if (dest && dest->kind == MBBuffer && dest->bytes >= (16ull << 20))
    fprintf(stderr, "MacBottle write pid=%d id=%llu offset=%llu bytes=%llu\n", getpid(), dest->number, offset, size);
  if (!record)
    return;
  unsigned i = 0;
  while (i < s->used && s->transfers[i].source != record->number)
    ++i;
  if (i == MBMaxSources) {
    fprintf(stderr, "MacBottle transferOverflow pid=%d\n", getpid());
    return;
  }
  if (i == s->used)
    s->transfers[s->used++].source = record->number;
  MBTransfer *t = &s->transfers[i];
  t->copies++;
  if (texture)
    t->texture += size;
  else
    t->buffer += size;
}

static void mb_stage_commit(MBSubmission *s, bool present, bool split) {
  if (!mb_trace_gpu)
    return;
  s->frame = present ? atomic_fetch_add(&mb_frame, 1) : atomic_load(&mb_frame);
  if (split && s->passes)
    s->passes->overflow = true;
  for (unsigned i = 0; i < s->used; i++) {
    MBTransfer t = s->transfers[i];
    fprintf(stderr, "MacBottle transfer pid=%d frame=%llu id=%llu buffer=%llu texture=%llu copies=%llu\n",
            getpid(), s->frame, t.source, t.buffer, t.texture, t.copies);
  }
  if (present)
    fprintf(stderr, "MacBottle present pid=%d frame=%llu timeNs=%llu\n", getpid(), s->frame,
            clock_gettime_nsec_np(CLOCK_MONOTONIC));
}

static void mb_stage_report(MBSubmission *s, double duration) {
  MBPasses *p = s->passes;
  if (!p || !p->count || duration <= 0)
    return;
  @autoreleasepool {
    NSData *data = [p->heap resolveCounterRange:NSMakeRange(0, p->count + 1)];
    if (data.length != (p->count + 1) * sizeof(MTL4TimestampHeapEntry))
      return;
    const MTL4TimestampHeapEntry *t = data.bytes;
    char fields[MBMaxPasses * 32 + 1] = {0};
    size_t used = 0;
    for (unsigned i = 0; i < p->count; i++) {
      uint64_t a = t[i].timestamp, b = t[i + 1].timestamp;
      uint64_t ns = a && b > a && b - a < p->frequency ? (b - a) * 1e9 / p->frequency : 0;
      used += snprintf(fields + used, sizeof(fields) - used, " %u,%llu", p->types[i], ns);
    }
    fprintf(stderr, "MacBottle stages pid=%d frame=%llu gpuNs=%llu incomplete=%d%s\n", getpid(), s->frame,
            (uint64_t)(duration * 1e9), p->overflow, fields);
  }
}
