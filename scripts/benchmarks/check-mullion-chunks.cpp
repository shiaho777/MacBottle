#include "mullion-icb-chunks.hpp"
#include "check-mullion-image.hpp"
#include <cassert>
#include <initializer_list>
#include <cstdio>
#include <cstdlib>

using namespace mullion::icb;

static uint32_t mask(uint32_t i, bool indexed) {
  if (!indexed)
    return i % 23 ? 1 : 0;
  if (i % 32768 < 2 || i % 32768 == 32767)
    return 15;
  return i % 79 ? 1 : (i / 79) % 16;
}

static uint32_t run(uint32_t total, bool indexed, uint32_t raw, bool counted, bool compact = false,
                    uint32_t capacity = slots) {
  constexpr uint64_t start = (1ull << 32) + 8;
  constexpr uint32_t bytes = 36;
  static uint32_t commands[slots];
  const uint32_t used = !counted || raw > total ? total : raw;
  Image reference, actual;
  for (uint32_t i = 0; i < used; i++)
    for (uint32_t part = 0; part < 4; part++)
      if (mask(i, indexed) & (1u << part))
        reference.blend(i * 4 + part + 1);
  uint32_t passes = 0, visited = 0, resets = 0;
  bool ok = encode(total, indexed, start, bytes, [&](Chunk chunk, uint64_t offset) {
    assert(chunk.base == visited && offset == start + uint64_t(visited) * bytes);
    assert(chunk.count && chunk.count <= capacity / chunk.stride && capacity <= slots);
    assert(chunk.capacity == capacity && chunk.compact == (indexed && compact));
    uint32_t count = chunk.count;
    if (counted)
      count = raw <= chunk.base ? 0 : raw - chunk.base < count ? raw - chunk.base : count;
    uint32_t prefix[slots / indexedSlots / MB_ICB_GROUP + 1]{};
    if (chunk.compact) {
      for (uint32_t i = 0; i < count; ++i)
        prefix[i / MB_ICB_GROUP + 1] += 1 + __builtin_popcount(mask(chunk.base + i, true) & 14u);
      for (uint32_t group = 1; group <= slots / indexedSlots / MB_ICB_GROUP; ++group)
        prefix[group] += prefix[group - 1];
    }
    uint32_t length = chunk.compact ? prefix[(count + MB_ICB_GROUP - 1) / MB_ICB_GROUP] : count * chunk.stride;
    assert(length <= capacity);
    for (uint32_t i = count; i-- > 0;) {
      uint32_t id = uint32_t((offset - start) / bytes) + i;
      uint32_t cursor = i * chunk.stride;
      uint32_t parts = mask(id, indexed);
      if (chunk.compact) {
        uint32_t &end = prefix[i / MB_ICB_GROUP + 1];
        end -= 1 + __builtin_popcount(parts & 14u);
        cursor = end;
      }
      commands[cursor++] = parts & 1 ? 4 * id + 1 : 0;
      for (uint32_t part = 1; part < 4; part++)
        if (parts & (1u << part))
          commands[cursor++] = 4 * id + part + 1;
      while (!chunk.compact && cursor < (i + 1) * chunk.stride)
        commands[cursor++] = 0;
    }
    for (uint32_t i = 0; i < length; i++)
      actual.blend(commands[i]);
    visited += chunk.count;
    assert(chunk.last == (visited == total));
    resets += chunk.last;
    passes++;
    return true;
  }, capacity, compact);
  assert(ok && visited == total && resets == (total != 0));
  assert(actual.hash == reference.hash && reference.draws == actual.draws);
  for (unsigned i = 0; i < 4096; i++)
    assert(reference.pixels[i] == actual.pixels[i]);
  return passes;
}

static void checkPasses() {
  struct View { float TopLeftX, TopLeftY, Width, Height; };
  struct Rect { int left, top, right, bottom; };
  View views[] = {{0, 0, 64, 64}, {8, 8, 24, 24}};
  Rect rects[] = {{0, 0, 0, 64}, {32, 0, 64, 64}};
  assert(!mayCover(views, 2, rects, 2));
  assert(!mayCover(views, 0, rects, 2) && !mayCover(views, 2, rects, 0));
  rects[1].left = 31;
  assert(mayCover(views, 2, rects, 2) && !mayCover(views, 1, rects, 2));
  views[1].Width = NAN;
  assert(mayCover(views, 2, rects, 2));
  for (int origin = -8; origin <= 8; ++origin) {
    for (int x = -4; x <= 8; ++x) {
      View view{origin + 0.75f, 0, 2.5f, 1};
      Rect rect{x, 0, x + 2, 1};
      bool pixel = false;
      for (int i = 0; i < 16; ++i)
        pixel |= i >= origin && i < origin + 3 && i >= x && i < x + 2;
      assert(mayCover(&view, 1, &rect, 1) == pixel);
    }
  }
  struct Attachment {
    int attachment = 0, resolve_attachment = 0, level = 0, slice = 0, depth_plane = 0;
    int load_action = 1, store_action = 2;
  };
  struct Pass {
    Attachment colors[2]{{1}}, depth{}, stencil{};
    int cmd_tail = 1, icb_tail = 1, before_tail = 2, icb_before_tail = 2, overlap = 3;
    bool late = false, stamps = false, statistics = false, omitted = false, most = false;
    bool visibility_buffer = false, use_visibility_result = false, clear_sample_count = false;
    int render_target_count = 1, render_target_array_length = 1, render_target_width = 64, render_target_height = 64;
  };
  Pass pass;
  assert(canElide(pass, 3, 1, 2));
  auto keep = [&](auto change) {
    Pass next = pass;
    change(next);
    assert(!canElide(next, 3, 1, 2));
  };
  keep([](Pass &p) { ++p.cmd_tail; });
  keep([](Pass &p) { ++p.before_tail; });
  keep([](Pass &p) { ++p.overlap; });
  keep([](Pass &p) { ++p.colors[0].load_action; });
  keep([](Pass &p) { ++p.colors[0].store_action; });
  keep([](Pass &p) { ++p.colors[1].resolve_attachment; });
  keep([](Pass &p) { p.depth.attachment = 1; ++p.depth.load_action; });
  keep([](Pass &p) { p.stencil.attachment = 1; ++p.stencil.store_action; });
  for (auto flag : {&Pass::late, &Pass::stamps, &Pass::statistics, &Pass::omitted, &Pass::most,
                    &Pass::visibility_buffer, &Pass::use_visibility_result, &Pass::clear_sample_count})
    keep([=](Pass &p) { p.*flag = true; });
  assert(overwrittenColor(pass, pass));
  auto reject = [&](auto change) {
    Pass next = pass;
    change(next);
    assert(!overwrittenColor(pass, next) && !overwrittenColor(next, pass));
  };
  reject([](Pass &p) { ++p.colors[0].attachment; });
  reject([](Pass &p) { ++p.colors[0].level; });
  reject([](Pass &p) { ++p.colors[0].slice; });
  reject([](Pass &p) { ++p.colors[0].depth_plane; });
  reject([](Pass &p) { ++p.colors[0].resolve_attachment; });
  reject([](Pass &p) { ++p.depth.attachment; });
  reject([](Pass &p) { ++p.stencil.attachment; });
  reject([](Pass &p) { ++p.render_target_count; });
  reject([](Pass &p) { ++p.render_target_array_length; });
  reject([](Pass &p) { --p.render_target_width; });
  reject([](Pass &p) { --p.render_target_height; });
}

int main() {
  checkPasses();
  constexpr uint64_t origin = (1ull << 34) + 4096;
  constexpr size_t bytes = streamBytes(240000, 32768, true, true);
  StreamBinding binding{17, origin, 256 + bytes};
  assert(binding.covers(origin + 256, bytes));
  assert(!binding.covers(origin - 1, 1) && !binding.covers(origin + 256, bytes + 1));
  assert(!StreamBinding{}.covers(0, bytes));
  StreamBinding overflow{17, UINT64_MAX - 64, 128};
  assert(!overflow.covers(UINT64_MAX - 32, 64));
  unsigned grids = 0;
  bool bound = encode(240000, true, 0, 20, [&](Chunk chunk, uint64_t) {
    chunk.binding = binding;
    StreamBinding grown{18, origin + (1ull << 32), binding.length * 2};
    assert(!grown.covers(chunk.cursor, sizeof(StreamCursor)));
    assert(chunk.binding.buffer == 17 && chunk.binding.gridOffset(chunk.cursor) == 264 + grids * sizeof(StreamCursor));
    assert(chunk.binding.gridOffset(chunk.cursor) % 4 == 0);
    if (!grids) assert(chunk.binding.gridOffset(chunk.cursor + cursorBytes) == 264 + cursorBytes);
    ++grids;
    return true;
  }, 32768, true, origin + 256, true, true);
  assert(bound && grids == 30);
  static_assert(!eligible(32768, true, 0, 20, UINT64_MAX));
  static_assert(eligible(32769, true, 0, 20, 32769 * 20));
  static_assert(!eligible(32769, true, 0, 20, 32769 * 20 - 1));
  static_assert(!eligible(UINT32_MAX, true, 0, 20, UINT64_MAX));
  static_assert(!eligible(32769, true, UINT64_MAX - 3, 20, UINT64_MAX));
  static_assert(!eligible(32769, true, 0, 16, UINT64_MAX));
  static_assert(!eligible(131073, false, 0, 17, UINT64_MAX));
  static_assert(eligible(131073, false, 0, 16, UINT64_MAX));
  static_assert(adjacent(128, 33, 16, 656, 31, 64));
  static_assert(!adjacent(128, 33, 16, 656, 32, 64));
  static_assert(!adjacent(128, 33, 16, 652, 31, 64));
  static_assert(!adjacent(UINT64_MAX - 16, 1, 16, UINT64_MAX, 1, 64));
  static_assert(eligible(16385, true, 0, 20, UINT64_MAX, MB_ICB_MIN_SLOTS));
  static_assert(!eligible(524289, true, 0, 20, UINT64_MAX, MB_ICB_MIN_SLOTS));
  static_assert(!eligible(32769, true, 0, 20, UINT64_MAX, MB_ICB_MIN_SLOTS - 1));
  constexpr uint64_t gb = 1ull << 30;
  assert(!mb_chunk_capacity(2, 16 * gb) && !mb_chunk_capacity(1, 3 * gb));
  assert(mb_chunk_capacity(1, 4 * gb) == 65536 && mb_chunk_capacity(1, 5 * gb) == slots);
  assert(mb_chunk_capacity(1, 9 * gb) == 262144 && !mb_icb_room(24 * gb, 18 * gb, 0, 9 * gb, 4));
  for (bool stream : {false, true}) {
    OrderedReuse reuse;
    uint32_t blocks = 0;
    bool success = encode(240000, true, 0, 20, [&](Chunk chunk, uint64_t) {
      chunk.required_id = reuse.id;
      assert(chunk.required_id == (blocks ? 37u : 0u));
      ++blocks;
      return reuse.accept(37);
    }, stream ? MB_ICB_MIN_SLOTS : slots, stream, stream ? 4096 : 0);
    assert(success && blocks == (stream ? 15u : 8u));
    assert(!reuse.accept(38) && !reuse.accept(0) && reuse.id == 37);
  }
  uint32_t calls = 0;
  bool ok = encode(240000, true, 0, 20, [&](Chunk, uint64_t) { return ++calls < 3; });
  assert(!ok && calls == 3);
  unsigned cases = 0;
  for (uint32_t capacity = MB_ICB_MIN_SLOTS; capacity <= slots; capacity *= 2) {
    uint32_t counts[] = {0, 1, 127, 128, 129, 16383, 16384, 16385, 32767, 32768, 32769, UINT32_MAX};
    for (uint32_t count : counts) {
      uint32_t passes = run(240000, true, count, true, true, capacity);
      assert(passes == (960000 + capacity - 1) / capacity);
      ++cases;
    }
  }
  for (unsigned mode = 0; mode < 2; mode++) {
    uint32_t step = slots / (mode ? 4 : 1);
    uint32_t sizes[] = {0, 1, step - 1, step, step + 1, 2 * step + 3, 240000};
    for (uint32_t size : sizes) {
      uint32_t counts[] = {0, 1, step - 1, step, step + 1, size, UINT32_MAX};
      for (uint32_t count : counts) {
        run(size, mode, count, true);
        cases++;
      }
      uint32_t passes = run(size, mode, 0, false);
      assert(passes == (size + step - 1) / step);
      cases++;
    }
  }
  printf("cases=%u pixels=4096 slots=%u slotBytes=%zu indexedPasses=%u\n",
         cases, slots, slots * sizeof(uint32_t), run(240000, true, 240000, true));
}
