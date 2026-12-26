set -eu
cd "$(dirname "$0")"
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
sed -n '/R"MSL(/,/^)MSL";/p' mullion-icb-scan.hpp | sed '/R"MSL(/d;/^)MSL";/d' > "$dir/scan.inc"
cat > "$dir/scan.cpp" <<'CPP'
#include "mullion-icb-chunks.hpp"
#include "check-mullion-image.hpp"
#include <cassert>
#include <cstdio>
#include <cstdint>
#define device
#define threadgroup
using uint = uint32_t;
using ulong = uint64_t;
using atomic_uint = uint;
uint mb_group = 1;
constexpr uint mb_stride = 20, memory_order_relaxed = 0;
namespace mem_flags { constexpr uint mem_threadgroup = 0; }
struct uint2 { uint x, y; };
struct indexed { uint index_count_per_instance, instance_count, start_index_location, vertex, first; };
struct d3d12_arguments { indexed draw_indexed; };
struct mullion_render_command_data {
  uint index_buffer_format, index_buffer_size, zero_count, zeros, max_count;
  char *argument_buffer;
  uint *chunk_states;
  uint2 execution_range;
  mullion::icb::StreamCursor *chunk_cursor = nullptr;
  uint icb_capacity = 0, chunk_base = 0, chunk_total = 0;
  uint *max_count_buffer = nullptr;
  uint chunk_planned = 0;
};
uint min(uint a, uint b) { return a < b ? a : b; }
void threadgroup_barrier(uint) {}
void atomic_store_explicit(uint *p, uint value, uint) { *p = value; }
uint atomic_exchange_explicit(uint *p, uint value, uint) {
  uint old = *p;
  *p = value;
  return old;
}
uint atomic_load_explicit(uint *p, uint) { return *p; }
bool atomic_compare_exchange_weak_explicit(uint *p, uint *old, uint value, uint, uint) {
  if (*p != *old) return false;
  *p = value;
  return true;
}
#include "scan.inc"
#undef device
#undef threadgroup
#include "check-mullion-stream.hpp"
#include "check-mullion-plan.hpp"

int main() {
  constexpr uint commands = 257;
  d3d12_arguments args[commands]{};
  uint states[commands]{}, expected[commands]{};
  uint cases = 0;
  for (uint bytes = 2; bytes <= 4; bytes += 2) {
    uint period = uint((1ull << 32) / bytes);
    uint counts[] = {0, 1, 127, 128, 129, commands};
    for (uint limit = 0; limit <= 16; limit += 4) {
      for (uint used : counts) {
        mullion_render_command_data data{bytes == 4 ? 42u : 57u, limit * bytes, 32, 1, used,
                                        reinterpret_cast<char *>(args), states, {0,0}};
        uint length = 0;
        for (uint i = 0; i < commands; i++) {
          uint start = i % 2 ? period - 1 - (i % 11) : (i % 25);
          uint n = i % 32;
          args[i].draw_indexed = {n, 1, start, 0, 0};
          expected[i] = length;
          if (i >= used) continue;
          bool seen[4]{true, false, false, false};
          for (uint j = 0; j < n; ++j) {
            ulong address = ulong(start + j) * bytes;
            uint part = (address >> 32) * 2 + (uint(address) >= data.index_buffer_size);
            seen[part] = true;
          }
          for (bool present : seen) length += present;
        }
        for (uint order = 0; order < 3; ++order) {
          for (uint &v : states) v = 0;
          data.execution_range = uint2(1, UINT32_MAX);
          for (uint k = 0; k < commands; ++k) {
            uint x = order == 0 ? k : order == 1 ? commands - k - 1 : (k * 131) % commands;
            uint sums[1]{}, observed = 0;
            assert(mb_scan(data, x, 0, commands, sums, observed) == expected[x]);
          }
          assert(data.execution_range.x == 0 && data.execution_range.y == length && length <= used * 4);
          ++cases;
        }
      }
    }
  }
  check_stream();
  check_plan();
  printf("scanCases=%u simulatedLanes=1 groups=%u\n", cases, commands);
}
CPP
nice -n 15 "${CXX:-clang++}" -I. -std=c++20 -O0 -Wall -Wextra -Werror "$dir/scan.cpp" -o "$dir/scan"
"$dir/scan"
