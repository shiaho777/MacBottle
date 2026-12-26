#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <sys/sysctl.h>
#include <sys/resource.h>
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <string>
#include "mullion-icb-chunks.hpp"
#include "mullion-icb-scan.hpp"

using namespace mullion::icb;
using uint = uint32_t;
#ifdef MB_FULL_ICB
constexpr uint scale = 4;
#else
constexpr uint scale = 1;
#endif
constexpr uint capacity = 2048 * scale * scale, batches = 12, perBatch = 1250 * scale * scale;
constexpr uint total = batches * perBatch, regionBytes = 8192;
constexpr uint step = capacity / indexedSlots, side = 128 * scale, stride = 256;
constexpr uint separate = batches * ((perBatch + step - 1) / step);
static_assert(total < 15360 * scale * scale && total <= maxPasses * step);
enum Mode { Direct, Planned, Adaptive, Compact, Fused };
const char *names[] = {"direct", "planned", "adaptive", "compact", "fused"};
const char *scenes[] = {"single", "mixed", "sparse"};
struct Args { uint count, instances, start, vertex, token; };
struct Params {
  MTLResourceID commands;
  uint64_t argument, index, count, rows, states;
  uint format, bytes, zeroCount, cap, base, maximum, total, mode;
  uint range[2], done, padding;
};
static_assert(sizeof(Args) == 20 && sizeof(Params) == 96 && offsetof(Params, range) == 80);

static void check(bool ok, const char *reason, NSError *error = nil) {
  if (ok) return;
  fprintf(stderr, "%s %s\n", reason, error ? error.localizedDescription.UTF8String : "");
  exit(1);
}

static void budget(id<MTLDevice> device) {
  int level = 0;
  size_t n = sizeof(level);
  check(!sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &n, nullptr, 0) && level == 1,
        "Stop: system memory pressure");
  if (device)
    check(device.currentAllocatedSize < 48 * 1024 * 1024, "Stop: Metal allocation limit");
}

static NSString *source() {
  std::string code = R"MSL(
#include <metal_stdlib>
using namespace metal;
struct indexed { uint index_count_per_instance, instance_count, start_index_location, base_vertex, token; };
struct d3d12_arguments { indexed draw_indexed; };
struct Cursor { uint first, remaining, x, y, z, limit, baseSlot, length; };
struct mullion_render_command_data {
  command_buffer commands;
  device char *argument_buffer;
  device uint *zeros, *max_count_buffer;
  device Cursor *chunk_cursor;
  device atomic_uint *chunk_states;
  uint index_buffer_format, index_buffer_size, zero_count, icb_capacity;
  uint chunk_base, max_count, chunk_total, chunk_planned;
  uint2 execution_range;
  uint extras_done, padding;
};
static_assert(sizeof(mullion_render_command_data) == 96, "params");
constant uint mb_group = 128;
constant uint mb_stride = 20;
)MSL";
  code += "constant uint side = " + std::to_string(side) + ";\n";
  code += rangeSource;
  code += scanSource;
  code += planSource;
  code += R"MSL(
kernel void fill(uint x [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]],
                 uint groups [[threadgroups_per_grid]], device mullion_render_command_data &d [[buffer(30)]]) {
  threadgroup uint sums[128];
  threadgroup uint observed;
  uint i, slot, active = 0;
  bool planned = mb_planned(d);
  if (planned) {
    device Cursor &row = *d.chunk_cursor;
    if (!x) d.execution_range = uint2(0, row.length);
    if (!row.limit) return;
    i = mb_fill_index(d, x);
    uint width = mb_absolute_width(d, i, row.first + row.limit);
    uint end = mb_inclusive(width, lane, sums);
    if (!width || i < row.first || i - row.first >= chunk_count(d)) return;
    slot = mb_planned_slot(d, i, end, width);
  } else {
    active = mb_groups(d, groups, x);
    if (x / mb_group >= active) return;
    slot = mb_scan(d, x, lane, active, sums, observed);
    i = uint(mb_source(d, x));
  }
  if (slot < d.icb_capacity) {
    device indexed &a = reinterpret_cast<device indexed *>(d.argument_buffer)[i];
    render_command cmd(d.commands, slot);
    cmd.reset();
    if (a.index_count_per_instance && a.instance_count)
      cmd.draw_indexed_primitives(primitive_type::point, 2, d.zeros, 1, 0, a.token);
    if (a.index_count_per_instance == 4 && slot + 1 < d.icb_capacity) {
      render_command extra(d.commands, slot + 1);
      extra.reset();
      if (a.instance_count)
        extra.draw_indexed_primitives(primitive_type::point, 2, d.zeros + 2, 1, 0, a.token);
    }
  }
  if (planned) return;
  threadgroup_barrier(mem_flags::mem_device);
  if (lane) return;
  device atomic_uint *done = reinterpret_cast<device atomic_uint *>(&d.extras_done);
  atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);
  if (atomic_fetch_add_explicit(done, 1, memory_order_relaxed) + 1 != active) return;
  atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);
  mb_finish(d, active);
  for (uint g = 0; g < active; ++g) atomic_store_explicit(d.chunk_states + g, 0, memory_order_relaxed);
  atomic_store_explicit(done, 0, memory_order_relaxed);
}

struct Point { float4 position [[position]]; float size [[point_size]]; float4 color; };
vertex Point vs(uint v [[vertex_id]], uint inst [[instance_id]]) {
  uint token = inst + v / 2;
  uint p = (v & 1) ? (side * side * 15 / 16) + token % (side * side / 64) : token;
  float2 xy = (float2(p % side, p / side) + 0.5f) / (side * 0.5f) - 1;
  uint h = (token + 1) * 2654435761u;
  return {float4(xy.x, -xy.y, 0, 1), 1, float4(float3(h & 255, (h >> 8) & 255, (h >> 16) & 255) / 255.f, 0.5f)};
}
fragment float4 fs(Point p [[stage_in]]) { return p.color; }
)MSL";
  return [NSString stringWithUTF8String:code.c_str()];
}

struct Harness {
  id<MTLDevice> device;
  id<MTLCommandQueue> queue;
  id<MTLIndirectCommandBuffer> commands;
  id<MTLBuffer> args, indices, controls, params, reference;
  id<MTLTexture> color;
  id<MTLComputePipelineState> plan, select, fill;
  id<MTLRenderPipelineState> pipeline;
  uint refCount = 0;
  std::array<uint, side * side> expected{}, pixels{};

  void setup() {
    budget(nil);
    device = MTLCreateSystemDefaultDevice();
    check(device && device.hasUnifiedMemory, "Need unified memory Metal device");
    queue = [device newCommandQueueWithMaxCommandBufferCount:2];
    NSError *err = nil;
    id<MTLLibrary> lib = [device newLibraryWithSource:source() options:nil error:&err];
    check(lib != nil, "Shader compilation failed", err);
    auto compute = [&](NSString *name) {
      NSError *error = nil;
      auto pso = [device newComputePipelineStateWithFunction:[lib newFunctionWithName:name] error:&error];
      check(pso && pso.maxTotalThreadsPerThreadgroup >= MB_ICB_GROUP, "Compute pipeline failed", error);
      return pso;
    };
    plan = compute(@"plan_indirect_commands");
    select = compute(@"select_indirect_path");
    fill = compute(@"fill");
    auto desc = [MTLRenderPipelineDescriptor new];
    desc.vertexFunction = [lib newFunctionWithName:@"vs"];
    desc.fragmentFunction = [lib newFunctionWithName:@"fs"];
    desc.supportIndirectCommandBuffers = YES;
    desc.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
    auto att = desc.colorAttachments[0];
    att.pixelFormat = MTLPixelFormatRGBA8Unorm;
    att.blendingEnabled = YES;
    att.sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
    att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    pipeline = [device newRenderPipelineStateWithDescriptor:desc error:&err];
    check(pipeline != nil, "Render pipeline failed", err);
    budget(device);
    auto icb = [MTLIndirectCommandBufferDescriptor new];
    icb.commandTypes = MTLIndirectCommandTypeDrawIndexed;
    icb.inheritPipelineState = YES;
    icb.inheritBuffers = YES;
    commands = [device newIndirectCommandBufferWithDescriptor:icb maxCommandCount:capacity options:MTLResourceStorageModePrivate];
    budget(device);
    auto buffer = [&](size_t size) {
      auto b = [device newBufferWithLength:size options:MTLResourceStorageModeShared];
      check(b != nil, "Buffer allocation failed");
      return b;
    };
    args = buffer(total * sizeof(Args));
    indices = buffer(4 * sizeof(uint));
    ((uint *)indices.contents)[1] = 1;
    reference = buffer(4 * total * sizeof(uint));
    controls = buffer(regionBytes * batches);
    params = buffer(stride * separate);
    auto t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:att.pixelFormat width:side height:side mipmapped:NO];
    t.storageMode = MTLStorageModeShared;
    t.usage = MTLTextureUsageRenderTarget;
    color = [device newTextureWithDescriptor:t];
    check(commands && queue && color, "Metal setup failed");
    fprintf(stderr, "device=%s slots=%u icbBytes=%lu\n", device.name.UTF8String, capacity, (unsigned long)commands.allocatedSize);
    budget(device);
  }

  void prepare(uint scene) {
    auto input = (Args *)args.contents;
    auto ref = (uint *)reference.contents;
    refCount = 0;
    for (uint i = 0; i < total; ++i) {
      bool active = scene != 2 || i % perBatch == perBatch - 1;
      uint n = scene == 1 && ((i * 2654435761u) >> 31) ? 4 : 2;
      input[i] = {active || (i & 1) ? n : 0, uint(active || !(i & 1)), 0, 0, i};
      if (active)
        for (uint j = 0; j < n; ++j) ref[refCount++] = i * 2 + (j == 1);
    }
  }

  void run(uint scene, Mode mode, int round) {
    @autoreleasepool {
      budget(device);
      uint64_t start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
      bool direct = mode == Direct, fused = mode == Fused;
      uint calls = direct || fused ? 1 : batches;
      uint n = total / calls, passes = direct ? 1 : (n + step - 1) / step;
      uint blocks = passes * calls;
      check(blocks <= separate && fusionBytes(total) <= regionBytes, "Invalid geometry");
      for (uint call = 0; !direct && call < calls; ++call) {
        uint64_t region = controls.gpuAddress + regionBytes * call;
        auto rows = (StreamCursor *)((char *)controls.contents + regionBytes * call);
        if (fused) {
          FusionSpan span{{}, {1, region, regionBytes}, rows, args.gpuAddress, 0, region, 1, 0, total};
          for (uint i = 0; i < batches; ++i) check(span.publish(perBatch), "Fusion overflow");
        }
        for (uint p = 0; p < passes; ++p) {
          auto d = (Params *)((char *)params.contents + stride * (p + passes * call));
          *d = {commands.gpuResourceID, args.gpuAddress + call * n * sizeof(Args), indices.gpuAddress,
                fused ? region + cursorBytes : 0, region + p * sizeof(StreamCursor),
                region + cursorBytes + sizeof(StreamCursor), 42, 8, 2, capacity, p * step,
                n - p * step, n, mode == Planned ? 1u : mode == Adaptive ? 2u : 3u, {0, UINT32_MAX}, 0, 0};
        }
      }
      auto cb = [queue commandBuffer];
      auto rp = [MTLRenderPassDescriptor renderPassDescriptor];
      auto a = rp.colorAttachments[0];
      a.texture = color;
      a.storeAction = MTLStoreActionStore;
      a.clearColor = MTLClearColorMake(0, 0, 0, 0);
      for (uint b = 0; b < blocks; ++b) {
        uint p = b % passes, off = (b / passes) * regionBytes;
        if (!direct) {
          auto c = [cb computeCommandEncoder];
          [c setBuffer:params offset:b * stride atIndex:30];
          [c useResource:args usage:MTLResourceUsageRead];
          [c useResource:controls usage:MTLResourceUsageRead | MTLResourceUsageWrite];
          [c useResource:indices usage:MTLResourceUsageRead];
          [c useResource:commands usage:MTLResourceUsageWrite];
          MTLSize group = MTLSizeMake(MB_ICB_GROUP, 1, 1);
          if (!p) {
            if (mode == Adaptive) {
              [c setComputePipelineState:select];
              [c dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:group];
              [c memoryBarrierWithScope:MTLBarrierScopeBuffers];
            }
            [c setComputePipelineState:plan];
            if (mode == Adaptive || fused)
              [c dispatchThreadgroupsWithIndirectBuffer:controls indirectBufferOffset:off + cursorBytes + offsetof(StreamCursor, x)
                                   threadsPerThreadgroup:group];
            else
              [c dispatchThreadgroups:MTLSizeMake(planGroups(n), 1, 1) threadsPerThreadgroup:group];
            [c memoryBarrierWithScope:MTLBarrierScopeBuffers];
          }
          [c setComputePipelineState:fill];
          [c dispatchThreadgroupsWithIndirectBuffer:controls indirectBufferOffset:off + p * sizeof(StreamCursor) + offsetof(StreamCursor, x)
                               threadsPerThreadgroup:group];
          [c endEncoding];
        }
        a.loadAction = b ? MTLLoadActionLoad : MTLLoadActionClear;
        auto r = [cb renderCommandEncoderWithDescriptor:rp];
        [r setRenderPipelineState:pipeline];
        if (direct) {
          [r drawIndexedPrimitives:MTLPrimitiveTypePoint indexCount:refCount indexType:MTLIndexTypeUInt32
                      indexBuffer:reference indexBufferOffset:0];
        } else {
          [r useResource:indices usage:MTLResourceUsageRead stages:MTLRenderStageVertex];
          [r executeCommandsInBuffer:commands indirectBuffer:params indirectBufferOffset:b * stride + offsetof(Params, range)];
        }
        [r endEncoding];
      }
      [cb commit];
      double cpu = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1e6;
      [cb waitUntilCompleted];
      check(cb.status == MTLCommandBufferStatusCompleted, "Command failed", cb.error);
      double gpu = (cb.GPUEndTime - cb.GPUStartTime) * 1000;
      check(gpu > 0 && gpu < 250, "Missing GPU time or slow submission");
      [color getBytes:pixels.data() bytesPerRow:4 * side fromRegion:MTLRegionMake2D(0, 0, side, side) mipmapLevel:0];
      uint live = 0, slotsUsed = 0;
      if (direct) {
        expected = pixels;
        check(std::count_if(pixels.begin(), pixels.begin() + total, [](uint v) { return v != 0; }) ==
              (scene == 2 ? batches : total), "Direct reference coverage failed");
        return;
      }
      for (uint b = 0; b < blocks; ++b) {
        auto d = (Params *)((char *)params.contents + stride * b);
        check(d->range[0] == 0 && d->range[1] <= capacity && !d->done, "Invalid GPU range");
        live += d->range[1] != 0;
        slotsUsed += d->range[1];
      }
      uint wanted = scene == 2 && (mode == Compact || fused) ? batches : scene == 2 ? total : refCount / 2;
      check(slotsUsed == wanted, "Slot count mismatch");
      auto mismatch = std::mismatch(pixels.begin(), pixels.end(), expected.begin()).first;
      if (mismatch != pixels.end()) {
        auto i = mismatch - pixels.begin();
        fprintf(stderr, "%s %s round=%d pixel=%td actual=%08x expected=%08x live=%u slots=%u\n",
                scenes[scene], names[mode], round, i, pixels[i], expected[i], live, slotsUsed);
        exit(1);
      }
      if (round >= 0) {
        printf("%s,%s,%d,%u,%u,%u,%.6f,%.6f,%lu\n", scenes[scene], names[mode], round, blocks, live, slotsUsed,
               cpu, gpu, (unsigned long)device.currentAllocatedSize);
        fflush(stdout);
      }
    }
  }
};

int main(int argc, char **argv) {
  @autoreleasepool {
    int rounds = argc == 1 ? 24 : atoi(argv[1]);
    check(rounds > 0 && rounds <= 64, "Choose 1 to 64 rounds");
    Harness h;
    h.setup();
    puts("scene,mode,round,passes,live,slots,cpu_ms,gpu_ms,metal_bytes");
    for (uint scene = 0; scene < 3; ++scene) {
      h.prepare(scene);
      h.run(scene, Direct, -1);
      for (int round = -4; round < rounds; ++round)
        for (int k = 0; k < 4; ++k)
          h.run(scene, Mode(1 + ((round + 4 + k) % 4)), round);
    }
    struct rusage usage{};
    getrusage(RUSAGE_SELF, &usage);
    fprintf(stderr, "pixelChecks=passed rssPeakBytes=%ld\n", usage.ru_maxrss);
  }
}
