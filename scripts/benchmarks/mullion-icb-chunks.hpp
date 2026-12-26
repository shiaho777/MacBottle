#pragma once
#include <cmath>
#include <cstddef>
#include <cstdint>
#include "mullion-icb-policy.h"

namespace mullion::icb {

inline constexpr uint32_t slots = 131072;
inline constexpr uint32_t indexedSlots = 4;
inline constexpr uint32_t maxPasses = 32;

static_assert(MB_ICB_GROUP * indexedSlots < 1024 && MB_ICB_MIN_SLOTS * maxPasses < (1u << 22));
static_assert(2 * MB_ICB_GROUP * indexedSlots <= MB_ICB_STREAM_SLOTS && maxPasses == 32);

struct StreamCursor {
  uint32_t first, remaining, x, y, z, limit, baseSlot, length;
};

static_assert(sizeof(StreamCursor) == 32 && offsetof(StreamCursor, x) == 8);
inline constexpr size_t cursorBytes = (maxPasses + 1) * sizeof(StreamCursor);

constexpr size_t scanBytes(uint32_t capacity) {
  return ((capacity + MB_ICB_GROUP - 1) / MB_ICB_GROUP + 2) * sizeof(uint32_t);
}

constexpr uint32_t planGroups(uint32_t total) {
  return total ? 1 + (total - 1) / (4 * MB_ICB_GROUP) : 1;
}

constexpr size_t planBytes(uint32_t total) {
  return cursorBytes + ((size_t(total) + 2 * MB_ICB_GROUP - 1) / (2 * MB_ICB_GROUP)) * sizeof(uint32_t);
}

constexpr size_t streamBytes(uint32_t total, uint32_t capacity, bool planned, bool adaptive) {
  size_t stream = cursorBytes + scanBytes(capacity);
  size_t plan = planBytes(total);
  if (adaptive)
    return sizeof(StreamCursor) + (stream > plan ? stream : plan);
  return planned ? plan : stream;
}

constexpr bool mayBeEmpty(uint32_t index, uint32_t total, uint32_t capacity, bool counted) {
  return index && (counted || uint64_t(index) * capacity >= total);
}

inline bool emptyPlannedBlock(const StreamCursor *rows, uint32_t index, uint32_t total) {
  if (!rows || !index || index >= maxPasses || !total)
    return false;
  const auto &summary = rows[maxPasses];
  const auto &row = rows[index];
  return summary.limit == total && summary.remaining <= total && summary.first <= index &&
         (summary.first ? summary.remaining && summary.baseSlot :
          !summary.baseSlot && (!summary.remaining || summary.length == 1)) &&
         row.baseSlot == summary.baseSlot &&
         row.first == summary.remaining && !row.remaining && !row.limit && !row.length &&
         row.x == 1 && row.y == 1 && row.z == 1;
}

template <typename Pass, typename Order, typename Load, typename Store>
bool canElide(const Pass &pass, Order ordered, Load load, Store store) {
  if (!pass.icb_tail || !pass.icb_before_tail || pass.cmd_tail != pass.icb_tail || pass.before_tail != pass.icb_before_tail ||
      pass.overlap != ordered || pass.late || pass.stamps || pass.statistics || pass.omitted ||
      pass.most || pass.visibility_buffer || pass.use_visibility_result || pass.clear_sample_count)
    return false;
  auto preserved = [=](const auto &target) {
    return !target.attachment ||
           (target.load_action == load && target.store_action == store);
  };
  for (const auto &color : pass.colors)
    if (color.resolve_attachment || !preserved(color))
      return false;
  return preserved(pass.depth) && preserved(pass.stencil);
}

struct PlanTicket {
  const StreamCursor *rows = nullptr;
  bool ready = false, staggered = false;

  template <typename Completed>
  bool skip(const void *plan, uint32_t index, uint32_t total, Completed completed) {
    if (!rows || plan != rows || !index)
      return false;
    if (!ready && staggered && index > 2 && (index & 3u))
      return false;
    if (!ready)
      ready = completed();
    return ready && emptyPlannedBlock(rows, index, total);
  }
};

struct StreamBinding {
  uintptr_t buffer = 0;
  uint64_t origin = 0, length = 0;

  bool covers(uint64_t address, size_t bytes) const {
    return buffer && address >= origin && address - origin <= length &&
           bytes <= length - (address - origin) && bytes <= UINT64_MAX - address;
  }

  uint64_t gridOffset(uint64_t address) const {
    return address - origin + offsetof(StreamCursor, x);
  }
};

struct Chunk {
  uint32_t base, count, stride;
  bool last;
  uint32_t capacity = slots;
  bool compact = false;
  uint64_t cursor = 0;
  uint32_t total = 0;
  uint64_t required_id = 0;
  uint64_t scratch = 0;
  bool planned = false;
  bool adaptive = false;
  StreamBinding binding{};
  bool fused = false;
  bool shared_plan = false;
};

template <typename Viewport, typename Rect>
bool mayCover(const Viewport *views, uint32_t viewCount, const Rect *rects, uint32_t rectCount) {
  for (uint32_t i = 0; i < viewCount && i < rectCount; ++i) {
    const auto &v = views[i];
    const auto &r = rects[i];
    if (r.right <= r.left || r.bottom <= r.top || r.right <= 0 || r.bottom <= 0)
      continue;
    double left = std::floor(v.TopLeftX), top = std::floor(v.TopLeftY);
    double right = std::floor(v.TopLeftX + v.Width), bottom = std::floor(v.TopLeftY + v.Height);
    if (!std::isfinite(left) || !std::isfinite(top) || !std::isfinite(right) || !std::isfinite(bottom))
      return true;
    if (right > 0 && bottom > 0 && right > left && bottom > top &&
        right > r.left && bottom > r.top && left < r.right && top < r.bottom)
      return true;
  }
  return false;
}

template <typename Pass>
bool overwrittenColor(const Pass &old, const Pass &next) {
  const auto &a = old.colors[0], &b = next.colors[0];
  return old.render_target_count == 1 && next.render_target_count == 1 &&
         !old.depth.attachment && !next.depth.attachment && !old.stencil.attachment && !next.stencil.attachment &&
         !a.resolve_attachment && !b.resolve_attachment && a.attachment && a.attachment == b.attachment &&
         a.level == b.level && a.slice == b.slice && a.depth_plane == b.depth_plane &&
         old.render_target_array_length == next.render_target_array_length &&
         old.render_target_width == next.render_target_width && old.render_target_height == next.render_target_height;
}

struct OrderedReuse {
  uint64_t id = 0;

  bool accept(uint64_t current) {
    if (!current || (id && id != current))
      return false;
    id = current;
    return true;
  }
};

constexpr uint32_t streamCapacity(uint32_t total) {
  return total <= MB_ICB_STREAM_SLOTS / indexedSlots * maxPasses ? MB_ICB_STREAM_SLOTS : MB_ICB_MIN_SLOTS;
}

constexpr bool eligible(uint32_t count, bool indexed, uint64_t offset, uint32_t bytes, uint64_t length,
                        uint32_t capacity = slots, bool streaming = false) {
  if (streaming && (!indexed || capacity != streamCapacity(count)))
    return false;
  if (capacity < (streaming ? MB_ICB_STREAM_SLOTS : MB_ICB_MIN_SLOTS) || capacity > 262144 || capacity % 16384)
    return false;
  const uint32_t step = capacity / (indexed ? indexedSlots : 1);
  return count > step && count <= step * maxPasses && bytes >= (indexed ? 20u : 16u) &&
         !(bytes % 4) && !(offset % 4) && offset <= length && uint64_t(count) * bytes <= length - offset;
}

constexpr bool adjacent(uint64_t start, uint64_t used, uint32_t stride, uint64_t next, uint32_t count,
                        uint32_t capacity) {
  return used <= capacity && count <= capacity - used && stride >= 16 && !(stride % 4) &&
         (used + count) <= (UINT64_MAX - start) / stride && start + used * stride == next;
}

struct FusionKey {
  const void *signature, *arguments, *pipeline, *root;
  uint64_t indices, order, barrier;
  uint32_t indexBytes, format, topology, stride, capacity;

  bool operator==(const FusionKey &) const = default;
};

constexpr uint32_t fusionLimit(uint64_t available, uint32_t stride, uint32_t capacity) {
  if (stride < 20 || stride % 4 || capacity != MB_ICB_STREAM_SLOTS)
    return 0;
  uint32_t limit = capacity / indexedSlots * maxPasses;
  return available / stride < limit ? uint32_t(available / stride) : limit;
}

constexpr size_t fusedBytes(uint32_t limit) {
  return planBytes(limit) + MB_ICB_GROUP * sizeof(uint32_t);
}

constexpr size_t fusionBytes(uint32_t limit) {
  return fusedBytes(limit) + sizeof(StreamCursor);
}

struct FusionSpan {
  FusionKey key{};
  StreamBinding binding{};
  StreamCursor *rows = nullptr;
  uint64_t address = 0, offset = 0, cursor = 0, resource = 0;
  uint32_t total = 0, limit = 0;

  bool accepts(const FusionKey &next, uint64_t at, uint64_t gpu, uint32_t count, uint64_t id) const {
    return rows && total && id && id == resource && key == next &&
           adjacent(offset, total, key.stride, at, count, limit) &&
           adjacent(address, total, key.stride, gpu, count, limit);
  }

  bool publish(uint32_t count) {
    if (!rows || !count || total > limit || count > limit - total ||
        !binding.covers(cursor, fusionBytes(limit)))
      return false;
    total += count;
    rows[maxPasses + 1] = {total, 0, planGroups(total), 1, 1, 0, 0, 0};
    return true;
  }

  void bind(Chunk &chunk) const {
    chunk.shared_plan = true;
    chunk.scratch += sizeof(StreamCursor);
    chunk.total = limit;
  }
};

constexpr bool streamable(uint32_t total, uint32_t budget, bool indexed, bool bindings) {
  return indexed && !bindings && budget >= streamCapacity(total) &&
         total > MB_ICB_MIN_SLOTS / indexedSlots && total <= MB_ICB_MIN_SLOTS / indexedSlots * maxPasses;
}

template <typename Encode>
bool encode(uint32_t total, bool indexed, uint64_t offset, uint32_t bytes, Encode &&emit,
            uint32_t capacity = slots, bool compact = false, uint64_t cursor = 0, bool planned = false,
            bool adaptive = false, uint32_t previous = 0) {
  if ((planned && !cursor) || (adaptive && !planned) || (previous && (!planned || adaptive || previous >= total)))
    return false;
  if (cursor && (!compact || !streamable(total, capacity, indexed, false) ||
                 (capacity != MB_ICB_MIN_SLOTS && capacity != MB_ICB_STREAM_SLOTS) ||
                 cursor % alignof(StreamCursor) || cursor > UINT64_MAX - streamBytes(total, capacity, planned, adaptive)))
    return false;
  if (capacity < (cursor ? MB_ICB_STREAM_SLOTS : MB_ICB_MIN_SLOTS) || capacity > 262144 || capacity % 16384)
    return false;
  const uint32_t stride = indexed ? indexedSlots : 1;
  const uint32_t step = capacity / stride;
  if (total > step * maxPasses || (bytes && total > (UINT64_MAX - offset) / bytes))
    return false;
  for (uint32_t base = (previous + step - 1) / step * step; base < total;) {
    const uint32_t count = total - base < step ? total - base : step;
    Chunk chunk{base, count, stride, count == total - base, capacity, compact && indexed};
    if (cursor) {
      chunk.planned = planned;
      chunk.adaptive = adaptive;
      chunk.cursor = cursor + (base / step) * sizeof(StreamCursor);
      chunk.scratch = cursor + cursorBytes + (adaptive ? sizeof(StreamCursor) : 0);
      chunk.total = total;
      chunk.count = total - base < capacity ? total - base : capacity;
    }
    if (!emit(chunk, cursor ? offset : offset + uint64_t(base) * bytes))
      return false;
    base += count;
  }
  return true;
}

}
