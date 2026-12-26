#pragma once

static void check_boundaries() {
  d3d12_arguments args[] = {{1, 1, 0, 0, 0}, {6, 1, 0, 0, 0}, {2, 1, 1, 0, 0},
                            {4, 1, (1u << 30) - 2, 0, 0}};
  const uint widths[] = {1, 2, 1, 3};
  for (uint capacity = 4; capacity <= 8; ++capacity) {
    mullion::icb::StreamCursor cursor[3]{};
    uint emitted = 0;
    for (uint pass = 0; pass < 2; ++pass) {
      uint states[6]{};
      uint first = cursor[pass].first;
      assert(first <= 4);
      mullion_render_command_data data{42, 16, 32, 1, 4 - first, reinterpret_cast<char *>(args),
                                      states, {0, UINT32_MAX}, cursor + pass, capacity, pass, 4};
      uint active = mb_groups(data, 4, 0);
      for (uint i = active; i-- > 0;) {
        uint sums[1]{}, observed = 0;
        assert(mb_width(data, i, active) == widths[first + i]);
        uint slot = mb_scan(data, i, 0, active, sums, observed);
        assert(slot == (i == 3 && capacity < 7 ? capacity : (i == 0 ? 0u : i == 1 ? 1u : i == 2 ? 3u : 4u)));
      }
      if (active) mb_finish(data, active);
      assert(cursor[pass + 1].first == (capacity < 7 && !pass ? 3u : 4u));
      emitted += data.execution_range.y;
    }
    assert(emitted == 7);
  }
}

template <uint cap>
static void check_capacity() {
  using namespace mullion::icb;
  static_assert(streamable(524288, slots, true, false));
  static_assert(!streamable(524289, slots, true, false));
  static_assert(!streamable(240000, slots, true, true));
  static_assert(!streamable(240000, slots, false, false));
  static_assert(!streamable(240000, 0, true, false));
  static_assert(streamCapacity(240000) == 32768 && streamCapacity(262144) == 32768);
  static_assert(streamCapacity(262145) == 65536 && !streamable(262145, 32768, true, false));
  static_assert(!eligible(262144, true, 0, 20, UINT64_MAX, 32768));
  static_assert(eligible(262144, true, 0, 20, UINT64_MAX, 32768, true));
  static_assert(eligible(262145, true, 0, 20, UINT64_MAX, 65536, true));
  static_assert(!eligible(262145, true, 0, 20, UINT64_MAX, 32768, true));
  auto reject = [](Chunk, uint64_t) { assert(false); return false; };
  assert(!encode(240000, true, 0, 20, reject, 32768, true, 0));
  assert(!encode(262145, true, 0, 20, reject, 32768, true, 4096));
  constexpr uint64_t start = (1ull << 32) + 20;
  static uint commands[cap];
  StreamCursor cursor[maxPasses + 1]{};
  uint states[scanBytes(cap) / sizeof(uint)]{};
  uint2 ranges[maxPasses] = {};
  assert(!encode(240000, true, 0, 20, reject, cap, true, UINT64_MAX - cursorBytes + 1));
  assert(!encode(240000, true, 0, 20, reject, cap, true, UINT64_MAX - cursorBytes - scanBytes(cap) + 1));
  assert(!encode(240000, true, 0, 20, reject, cap, true, 4098));
  constexpr uint total = 240000;
  uint counts[] = {UINT32_MAX, 0, 1, 127, 128, 129, cap - 1, cap, cap + 1, 239999, total};
  uint cases = 0;
  for (uint mode = 0; mode < 6; ++mode) {
    auto width = [mode](uint i) {
      if (!mode) return 1u;
      if (mode == 1) return 4u;
      if (mode == 2) return 1u + (i * 2654435761u >> 30);
      return i % cap == cap - (mode - 2) ? 4u : 1u;
    };
    for (uint raw : counts) {
      uint used = min(raw, total), passes = 0, nonempty = 0, executed = 0, visited = 0;
      uint direct = 0, previous = 0, scheduled = 0, emptyGroups = 0;
      Image reference, actual;
      for (uint i = 0; i < used; ++i)
        for (uint j = 0; j < width(i); ++j)
          reference.blend(4 * i + j + 1);
      OrderedReuse reuse;
      bool ok = encode(total, true, start, 20, [&](Chunk chunk, uint64_t offset) {
        assert(reuse.accept(1));
        assert(offset == start && chunk.cursor == 4096 + passes * sizeof(StreamCursor));
        assert(chunk.compact && chunk.total == total && chunk.capacity == cap);
        assert(chunk.scratch == 4096 + cursorBytes && chunk.cursor + sizeof(StreamCursor) <= chunk.scratch);
        assert(cursor[passes].first == visited && visited <= used);
        uint full = (chunk.count + mb_group - 1) / mb_group;
        uint grid = passes ? cursor[passes].x : full;
        assert(grid && grid <= full);
        if (passes) {
          assert(cursor[passes].remaining == used - visited);
          assert(cursor[passes].y == 1 && cursor[passes].z == 1);
        }
        direct += full;
        scheduled += grid;
        uint available = min(used - visited, chunk.count);
        uint prior = (available + mb_group - 1) / mb_group;
        previous += passes ? (prior ? prior : 1u) : full;
        mullion_render_command_data data{42, 0, 0, 1, chunk.count, nullptr, states, ranges[passes],
                                        cursor + passes, cap, chunk.base, total, raw == total ? nullptr : &raw};
        uint n = chunk_count(data);
        assert(n <= available && n >= min(available, cap / indexedSlots));
        uint active = mb_groups(data, grid, 0);
        assert(active == (n + mb_group - 1) / mb_group);
        assert(passes ? grid == (active ? active : 1u) : grid >= active);
        if (!active) emptyGroups += grid;
        uint end = 0;
        if (active) {
          for (uint i = 0; i < n; ++i) end += width(visited + i);
          for (uint i = n; i-- > 0;) {
            uint source = uint(mb_source(data, i)), size = width(source);
            end -= size;
            uint slot = mb_place(data, i, n, end, size);
            if (slot == cap) continue;
            assert(slot + size <= cap);
            for (uint j = 0; j < size; ++j) commands[slot + j] = 4 * source + j + 1;
          }
        }
        if (active) {
          assert(states[active] && states[active + 1]);
          mb_finish(data, active);
          assert(!states[active] && !states[active + 1]);
        }
        ranges[passes] = data.execution_range;
        uint length = data.execution_range.y;
        assert(!data.execution_range.x && length <= cap);
        uint expected = 0;
        while (visited < used && width(visited) <= cap - expected)
          expected += width(visited++);
        assert(length == expected && cursor[passes + 1].first == visited && cursor[passes + 1].remaining == used - visited);
        for (uint i = 0; i < length; ++i) actual.blend(commands[i]);
        nonempty += length > 0;
        executed += length;
        ++passes;
        return true;
      }, cap, true, 4096);
      assert(ok && passes == (4 * total + cap - 1) / cap && visited == used && executed == reference.draws);
      assert(actual.hash == reference.hash && actual.draws == reference.draws);
      for (uint i = 0; i < 4096; ++i) assert(actual.pixels[i] == reference.pixels[i]);
      assert(scheduled <= previous && previous <= direct);
      if (!raw) assert(emptyGroups == cap / mb_group + passes - 1 && !executed && !nonempty);
      if (raw == UINT32_MAX && mode <= 2) {
        if (mode < 2) assert(nonempty == (mode ? passes : (total + cap - 1) / cap));
        if (!mode) assert(scheduled == (total + mb_group - 1) / mb_group + passes - nonempty);
        if (mode == 1 || mode == 2) assert(scheduled < previous);
        printf("mode=%u planned=%u nonempty=%u executed=%u capacity=%u directGroups=%u v4Groups=%u v5Groups=%u emptyGroups=%u\n",
               mode, passes, nonempty, executed, cap, direct, previous, scheduled, emptyGroups);
      }
      ++cases;
    }
  }
  constexpr uint worst = cap / indexedSlots * maxPasses;
  uint pass = 0;
  bool valid = encode(worst, true, start, 20, [&](Chunk chunk, uint64_t) {
    auto current = cursor + pass;
    assert(current->first == chunk.base && chunk.last == (pass + 1 == maxPasses));
    assert((chunk.cursor + offsetof(StreamCursor, x)) % 4 == 0);
    mullion_render_command_data data{42, 0, 0, 1, chunk.count, nullptr, states, {0, 0},
                                    current, cap, chunk.base, worst};
    uint active = mb_groups(data, cap / mb_group, 0);
    assert(active == (pass ? current->x : cap / mb_group));
    uint taken = cap / indexedSlots;
    assert(mb_place(data, taken - 1, chunk_count(data), cap - 4, 4) == cap - 4);
    if (chunk_count(data) >= taken * 2)
      mb_place(data, taken * 2 - 1, chunk_count(data), 2 * cap - 4, 4);
    mb_finish(data, active);
    assert(data.execution_range.y == cap);
    ++pass;
    return true;
  }, cap, true, 4096);
  assert(valid && pass == maxPasses && cursor[pass].first == worst && !cursor[pass].remaining);
  printf("streamCases=%u maxPasses=%u\n", cases, pass);
}

static void check_lookahead() {
  using namespace mullion::icb;
  constexpr uint count = 8;
  uint states[count + 2]{};
  for (uint bits = 0; bits < 65536; ++bits) {
    auto width = [bits](uint i) { return 1u + ((bits >> (2 * i)) & 3u); };
    StreamCursor cursors[count + 1]{};
    uint visited = 0;
    for (uint pass = 0; pass < count && visited < count; ++pass) {
      uint cap = 4 + bits % 5;
      mullion_render_command_data data{42, 0, 0, 1, min(cap, count - visited), nullptr, states, {0, 0},
                                      cursors + pass, cap, pass, count};
      uint n = chunk_count(data);
      uint consumed = 0;
      for (uint j = 0; j < n; ++j) {
        uint i = bits & 1 ? n - j - 1 : j;
        uint prefix = 0;
        for (uint k = 0; k < i; ++k) prefix += width(visited + k);
        uint slot = mb_place(data, i, n, prefix, width(visited + i));
        if (slot < cap) ++consumed;
      }
      mb_finish(data, n);
      uint expected = 0, start = visited;
      while (visited < count && width(visited) <= cap - expected)
        expected += width(visited++);
      assert(visited > start && visited == cursors[pass + 1].first);
      assert(expected == data.execution_range.y && visited == start + consumed);
    }
    assert(visited == count);
  }
}

static void check_stream() {
  check_boundaries();
  check_lookahead();
  mb_group = MB_ICB_GROUP;
  check_capacity<MB_ICB_MIN_SLOTS>();
  check_capacity<MB_ICB_STREAM_SLOTS>();
}
