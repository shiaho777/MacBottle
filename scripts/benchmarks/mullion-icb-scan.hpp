#pragma once

namespace mullion::icb {

inline constexpr auto rangeSource = R"MSL(
static uint chunk_remaining(device mullion_render_command_data &data) {
  if (data.chunk_base) return data.chunk_cursor->remaining;
  return data.max_count_buffer ? min(data.max_count_buffer[0], data.chunk_total) : data.chunk_total;
}

static bool mb_planned(device mullion_render_command_data &data) {
  return data.chunk_planned == 3 || data.chunk_planned == 1 || (data.chunk_planned == 2 && data.chunk_cursor->length != 0xffffffffu);
}

static uint chunk_count(device mullion_render_command_data &data) {
  uint limit = uint(data.max_count);
  if (mb_planned(data)) return min(limit, data.chunk_cursor->limit);
  if (data.chunk_cursor) {
    if (data.chunk_base) limit = min(limit, data.chunk_cursor->limit);
    return min(chunk_remaining(data), limit);
  }
  if (!data.max_count_buffer) return limit;
  uint raw = data.max_count_buffer[0];
  return raw > data.chunk_base ? min(raw - data.chunk_base, limit) : 0u;
}
)MSL";

inline constexpr auto scanSource = R"MSL(
static void mb_advance(device mullion_render_command_data &data, uint taken, uint bound) {
  uint left = chunk_remaining(data) - taken;
  uint limit = min(left, min(bound, data.icb_capacity));
  uint groups = (limit + mb_group - 1) / mb_group;
  data.chunk_cursor[1] = {data.chunk_cursor->first + taken, left, groups ? groups : 1u, 1u, 1u, limit, 0,
                          data.chunk_planned == 2 ? 0xffffffffu : 0u};
}

static void mb_finish(device mullion_render_command_data &data, uint active) {
  device atomic_uint *plan = data.chunk_states + active;
  uint taken = atomic_exchange_explicit(plan, 0, memory_order_relaxed);
  uint end = atomic_exchange_explicit(plan + 1, 0, memory_order_relaxed);
  uint bound = end > taken ? end - taken : data.icb_capacity;
  mb_advance(data, taken, bound);
}

static ulong mb_source(device mullion_render_command_data &data, ulong i) {
  return data.chunk_cursor ? ulong(data.chunk_cursor->first) + i : i;
}

static uint mb_groups(device mullion_render_command_data &data, uint groups, uint x) {
  if (!data.chunk_cursor) return groups;
  uint used = chunk_count(data);
  if (!used && !x) {
    mb_advance(data, 0, 0);
    data.execution_range = uint2(0, 0);
  }
  return (used + mb_group - 1) / mb_group;
}

static uint mb_place(device mullion_render_command_data &data, uint x, uint used, uint slot, uint width) {
  if (!data.chunk_cursor) return slot;
  uint cap = data.icb_capacity;
  if (x >= used) return cap;
  device atomic_uint *plan = data.chunk_states + (used + mb_group - 1) / mb_group;
  uint end = slot + width;
  if (slot < 2 * cap && (end >= 2 * cap || x + 1 == used)) {
    uint bound = end > 2 * cap ? x : x + 1 + (2 * cap - end);
    atomic_store_explicit(plan + 1, bound, memory_order_relaxed);
  }
  if (slot >= cap) return cap;
  bool fits = width <= cap - slot;
  if (!fits || slot + width == cap || x + 1 == used) {
    atomic_store_explicit(plan, x + uint(fits), memory_order_relaxed);
    data.execution_range = uint2(0, fits ? slot + width : slot);
  }
  return fits ? slot : cap;
}

static uint mb_absolute_width(device mullion_render_command_data &data, uint i, uint used) {
  if (i >= used) return 0;
  if (!data.zeros) return 1;
  device d3d12_arguments &arg = *reinterpret_cast<device d3d12_arguments *>(
      data.argument_buffer + ulong(i) * mb_stride);
  if (data.chunk_planned == 3 && (!arg.draw_indexed.index_count_per_instance || !arg.draw_indexed.instance_count))
    return 0;
  uint size = data.index_buffer_format == 42 ? 4u : 2u;
  uint limit = data.index_buffer_size / size;
  uint period = 0x80000000u / (size / 2u);
  uint start = arg.draw_indexed.start_index_location % period;
  uint n = arg.draw_indexed.index_count_per_instance;
  uint first = min(n, period - start), tail = n - first;
  uint inside = start < limit ? min(first, limit - start) : 0;
  return 1u + uint(data.zero_count && first > inside) + uint(tail && limit) +
         uint(data.zero_count && tail > limit);
}

static uint mb_sample_index(uint lane, uint used) {
  uint begin = lane * used / mb_group;
  uint span = (lane + 1) * used / mb_group - begin;
  uint jitter = (lane * 2654435761u + 1013904223u) >> 16;
  return begin + ((span * jitter) >> 16);
}

static uint mb_probe(device mullion_render_command_data &data, uint lane, uint used) {
  if (used <= data.icb_capacity / 4) return 1;
  return mb_absolute_width(data, mb_sample_index(lane, used), used);
}

static bool mb_choose(device mullion_render_command_data &data, uint used, uint sum) {
  uint fit = data.icb_capacity * mb_group / sum;
  uint overlap = used > fit ? used - fit : 0;
  uint repeated = overlap * min(sum - mb_group, 2 * mb_group) / (2 * mb_group);
  bool plan = repeated > used / 4 + 4 * mb_group;
  uint n = min(used, data.icb_capacity);
  uint groups = (n + mb_group - 1) / mb_group;
  data.chunk_cursor[0] = {0, used, groups ? groups : 1u, 1, 1, n, 0, plan ? 0u : 0xffffffffu};
  uint grid = plan ? 1 + (used - 1) / (4 * mb_group) : 1;
  data.chunk_cursor[33] = {0, 0, grid, 1, 1, 0, 0, 0};
  return plan;
}

static void mb_reset_stream(device mullion_render_command_data &data, uint lane) {
  for (uint i = lane; i < data.icb_capacity / mb_group + 2; i += mb_group)
    atomic_store_explicit(data.chunk_states + i, 0, memory_order_relaxed);
}

static uint mb_width(device mullion_render_command_data &data, uint i, uint used) {
  return i < used ? mb_absolute_width(data, uint(mb_source(data, i)), data.chunk_cursor ? data.chunk_total : used) : 0;
}

static uint mb_inclusive(uint n, uint lane, threadgroup uint *sums) {
  sums[lane] = n;
  threadgroup_barrier(mem_flags::mem_threadgroup);
  for (uint step = 1; step < mb_group; step *= 2) {
    uint add = lane < step ? 0 : sums[lane - step];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    sums[lane] += add;
    threadgroup_barrier(mem_flags::mem_threadgroup);
  }
  return sums[lane];
}

static void mb_record(device mullion_render_command_data &data, uint block, uint first, uint end,
                      uint used, uint base, uint length) {
  uint groups = (end + mb_group - 1) / mb_group - first / mb_group;
  data.chunk_cursor[block] = {first, used - first, length ? groups : 1u, 1u, 1u, end - first, base, length};
}

static uint mb_pair(uint a, uint b) {
  return a | (b << 10);
}

static uint mb_map_offset(device mullion_render_command_data &data) {
  return (data.chunk_total + 2 * mb_group - 1) / (2 * mb_group);
}

static uint mb_fill_index(device mullion_render_command_data &data, uint x) {
  uint first = data.chunk_cursor->first;
  if (data.chunk_planned == 3 && !data.chunk_base &&
      data.chunk_cursor->x < (data.chunk_cursor->limit + mb_group - 1) / mb_group) {
    uint tile = atomic_load_explicit(data.chunk_states + mb_map_offset(data) + x / mb_group, memory_order_relaxed);
    return tile * mb_group + x % mb_group;
  }
  return first / mb_group * mb_group + x;
}

static void mb_layout(device mullion_render_command_data &data, uint used) {
  uint first = 0, base = 0, prefix = 0, blocks = 0, live = 0;
  for (uint i = 0; i < used; i += 2 * mb_group) {
    device atomic_uint *entry = data.chunk_states + i / (2 * mb_group);
    uint pair = atomic_load_explicit(entry, memory_order_relaxed);
    uint a = pair & 1023u, b = pair >> 10;
    if (data.chunk_planned == 3 && !blocks && live <= mb_group) {
      device atomic_uint *map = data.chunk_states + mb_map_offset(data);
      if (a && live < mb_group) atomic_store_explicit(map + live, i / mb_group, memory_order_relaxed);
      live += uint(a != 0);
      if (b && live < mb_group) atomic_store_explicit(map + live, i / mb_group + 1, memory_order_relaxed);
      live += uint(b != 0);
    }
    atomic_store_explicit(entry, (prefix << 10) | a, memory_order_relaxed);
    if (prefix - base == data.icb_capacity) {
      mb_record(data, blocks++, first, i, used, base, prefix - base);
      first = i;
      base = prefix;
    }
    uint room = data.icb_capacity - (prefix - base);
    if (a + b <= room) {
      prefix += a + b;
      continue;
    }
    uint start = i;
    if (a <= room) {
      prefix += a;
      start += mb_group;
      b = 0;
    }
    for (uint j = start; j < min(start + mb_group, used); ++j) {
      uint width = mb_absolute_width(data, j, used);
      if (width > data.icb_capacity - (prefix - base)) {
        mb_record(data, blocks++, first, j, used, base, prefix - base);
        first = j;
        base = prefix;
      }
      prefix += width;
    }
    prefix += b;
  }
  if (prefix > base)
    mb_record(data, blocks++, first, used, used, base, prefix - base);
  if (blocks == 1 && live && live <= mb_group && live < data.chunk_cursor[0].x)
    data.chunk_cursor[0].x = live;
  for (uint i = blocks; i < 32; ++i)
    mb_record(data, i, used, used, used, prefix, 0);
  data.chunk_cursor[32] = {blocks, used, 1, 1, 1, data.chunk_total, prefix, uint(data.chunk_planned == 3)};
}

static uint mb_planned_slot(device mullion_render_command_data &data, uint i, uint local_end, uint width) {
  uint tile = i / mb_group;
  uint pair = atomic_load_explicit(data.chunk_states + tile / 2, memory_order_relaxed);
  uint base = (pair >> 10) + ((tile & 1) ? pair & 1023u : 0u);
  return base + local_end - width - data.chunk_cursor->baseSlot;
}

static uint mb_scan(device mullion_render_command_data &data, uint x, uint lane, uint groups,
                    threadgroup uint *sums, threadgroup uint &observed) {
  constexpr uint ready = 0x80000000u;
  uint group = x / mb_group;
  uint used = chunk_count(data);
  uint width = mb_width(data, x, used);
  uint local_end = mb_inclusive(width, lane, sums);
  uint total = sums[mb_group - 1];
  device atomic_uint *states = data.chunk_states;
  if (!lane) atomic_store_explicit(states + group, total + 1, memory_order_relaxed);
  uint base = 0;
  for (uint previous = group; previous > 0;) {
    --previous;
    if (!lane) {
      uint state = 0;
      for (uint attempt = 0; attempt < 4 && !state; ++attempt)
        state = atomic_load_explicit(states + previous, memory_order_relaxed);
      observed = state;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint value = observed;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (!value) {
      uint other = mb_width(data, previous * mb_group + lane, used);
      mb_inclusive(other, lane, sums);
      value = sums[mb_group - 1] + 1;
      if (!lane) {
        uint empty = 0;
        atomic_compare_exchange_weak_explicit(states + previous, &empty, value,
                                              memory_order_relaxed, memory_order_relaxed);
      }
    }
    base += (value & ~ready) - 1;
    if (value & ready) break;
  }
  if (!lane) {
    atomic_store_explicit(states + group, ready | (base + total + 1), memory_order_relaxed);
    if (!data.chunk_cursor && group + 1 == groups) data.execution_range = uint2(0, base + total);
  }
  return mb_place(data, x, used, base + local_end - width, width);
}
)MSL";

inline constexpr auto planSource = R"GPU(
[[kernel]] void select_indirect_path(uint lane [[thread_index_in_threadgroup]],
                                     uint sublane [[thread_index_in_simdgroup]],
                                     uint subgroup [[simdgroup_index_in_threadgroup]],
                                     uint subgroups [[simdgroups_per_threadgroup]],
                                     device mullion_render_command_data &data [[buffer(30)]]) {
  threadgroup uint sums[128];
  uint used = chunk_remaining(data);
  uint partial = simd_sum(mb_probe(data, lane, used));
  if (!sublane) sums[subgroup] = partial;
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (lane) return;
  uint sum = 0;
  for (uint k = 0; k < subgroups; ++k) sum += sums[k];
  mb_choose(data, used, sum);
}

[[kernel]] void plan_indirect_commands(uint x [[thread_position_in_grid]], uint lane [[thread_index_in_threadgroup]],
                                       uint sublane [[thread_index_in_simdgroup]],
                                       uint subgroup [[simdgroup_index_in_threadgroup]],
                                       uint subgroups [[simdgroups_per_threadgroup]],
                                       device mullion_render_command_data &data [[buffer(30)]]) {
  if (!mb_planned(data)) {
    mb_reset_stream(data, lane);
    return;
  }
  threadgroup uint4 sums[128];
  uint used = chunk_remaining(data);
  uint groups = used ? 1 + (used - 1) / (4 * mb_group) : 1;
  uint group = x / mb_group;
  if (group >= groups) return;
  uint tile = group * 4;
  uint4 widths;
  for (uint k = 0; k < 4; ++k)
    widths[k] = mb_absolute_width(data, (tile + k) * mb_group + lane, used);
  uint4 partial = simd_sum(widths);
  if (!sublane) sums[subgroup] = partial;
  threadgroup_barrier(mem_flags::mem_threadgroup);
  if (lane) return;
  uint4 total = 0;
  for (uint k = 0; k < subgroups; ++k) total += sums[k];
  for (uint k = 0; k < 4 && (tile + k) * mb_group < used; k += 2)
    atomic_store_explicit(data.chunk_states + (tile + k) / 2, mb_pair(total[k], total[k + 1]), memory_order_relaxed);
  device atomic_uint *done = reinterpret_cast<device atomic_uint *>(&data.extras_done);
  atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);
  if (atomic_fetch_add_explicit(done, 1, memory_order_relaxed) + 1 != groups) return;
  atomic_thread_fence(mem_flags::mem_device, memory_order_seq_cst, thread_scope_device);
  mb_layout(data, used);
  atomic_store_explicit(done, 0, memory_order_relaxed);
}
)GPU";

}
