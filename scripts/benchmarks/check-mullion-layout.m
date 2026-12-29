#import <Metal/Metal.h>
#include <assert.h>
#include <stdatomic.h>

struct WMTMemoryKeeper;
#include "winemetal_thunks.h"

static bool mb_chunks, mb_trace_gpu;
static _Atomic uint64_t mb_layout_hits[2], mb_layout_misses[2];

static void fill_texture_descriptor(MTLTextureDescriptor *desc, struct WMTTextureInfo *info) {
  desc.textureType = (MTLTextureType)info->type;
  desc.pixelFormat = (MTLPixelFormat)ORIGINAL_FORMAT(info->pixel_format);
  desc.width = info->width;
  desc.height = info->height;
  desc.depth = info->depth;
  desc.arrayLength = info->array_length;
  desc.mipmapLevelCount = info->mipmap_level_count;
  desc.sampleCount = info->sample_count;
  desc.usage = (MTLTextureUsage)info->usage;
  desc.resourceOptions = (MTLResourceOptions)info->options;
}

#include "mullion-layout.h"

int main(void) {
  @autoreleasepool {
    id<MTLDevice> device = MTLCreateSystemDefaultDevice();
    assert(device && device.registryID);
    struct WMTTextureInfo textures[2];
    MTLSizeAndAlign texture[2], buffer[2];
    for (unsigned i = 0; i < 2; ++i) {
      textures[i] = (struct WMTTextureInfo){.pixel_format = WMTPixelFormatRGBA8Unorm, .width = 1024 + i * 1024,
        .height = 768, .depth = 1, .array_length = 1, .type = WMTTextureType2D, .mipmap_level_count = 1,
        .sample_count = 1, .usage = WMTTextureUsageRenderTarget, .options = WMTResourceStorageModePrivate};
      texture[i] = mb_texture_layout(device, &textures[i]);
      buffer[i] = mb_buffer_layout(device, 65536 + i * 4096, 0);
      assert(texture[i].size && buffer[i].size);
    }
    mb_chunks = mb_trace_gpu = true;
    for (unsigned i = 0; i < 4; ++i) {
      unsigned n = i % 2;
      MTLSizeAndAlign t = mb_texture_layout(device, &textures[n]);
      MTLSizeAndAlign b = mb_buffer_layout(device, 65536 + n * 4096, 0);
      assert(t.size == texture[n].size && t.align == texture[n].align);
      assert(b.size == buffer[n].size && b.align == buffer[n].align);
    }
#ifdef MB_P4
    assert(mb_layout_hits[0] == 2 && mb_layout_hits[1] == 2);
#else
    assert(!mb_layout_hits[0] && !mb_layout_hits[1]);
#endif
    mb_trace_gpu = false;
    uint64_t total = 0;
    uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC);
    for (unsigned i = 0; i < 40000; ++i) {
      unsigned n = i % 2;
      total += mb_texture_layout(device, &textures[n]).size;
      total += mb_buffer_layout(device, 65536 + n * 4096, 0).size;
    }
    assert(total == 20000 * (texture[0].size + texture[1].size + buffer[0].size + buffer[1].size));
    printf("ms=%.4f total=%llu\n", (clock_gettime_nsec_np(CLOCK_MONOTONIC) - start) / 1e6, total);
    [device release];
  }
}
