#pragma once
#include <initializer_list>

static void check_fusion(d3d12_arguments *args) {
  using namespace mullion::icb;
  constexpr uint cap = MB_ICB_STREAM_SLOTS, step = cap / indexedSlots, limit = step * maxPasses;
  constexpr uint64_t address = (1ull << 34) + 16;
  static_assert(fusionLimit(UINT64_MAX, 20, cap) == limit && fusionBytes(limit) == 5696);
  static_assert(!fusionLimit(1000000, 18, cap) && !fusionLimit(UINT64_MAX, 20, 65536));
  static_assert(fusionLimit(400019, 20, cap) == 20000);
  StreamCursor rows[maxPasses + 2]{};
  uint states[limit / (2 * MB_ICB_GROUP) + MB_ICB_GROUP + 1]{};
  states[limit / (2 * MB_ICB_GROUP) + MB_ICB_GROUP] = 0xdeadbeef;
  FusionKey key{args, rows, states, args, 42, 1, 2, 16, 42, 4, mb_stride, cap};
  FusionSpan run{key, {11, 4096, fusionBytes(limit)}, rows, address, 16, 4096, 0, 0, limit};
  assert(!run.publish(0) && !run.publish(limit + 1));
  Chunk chunks[maxPasses]{};
  uint passes = 0, independent = 0, cases = 0, plans = 0;
  auto append = [&](uint count) {
    uint previous = run.total;
    uint64_t bytes = uint64_t(previous) * mb_stride;
    if (previous) {
      auto accepts = [&](const FusionKey &next) {
        return run.accepts(next, 16 + bytes, address + bytes, count, 73);
      };
      assert(accepts(key));
      for (auto field : {&FusionKey::signature, &FusionKey::arguments, &FusionKey::pipeline, &FusionKey::root}) {
        auto changed = key;
        changed.*field = nullptr;
        assert(!accepts(changed));
      }
      for (auto field : {&FusionKey::order, &FusionKey::barrier, &FusionKey::indices}) {
        auto changed = key;
        ++(changed.*field);
        assert(!accepts(changed));
      }
      for (auto field : {&FusionKey::indexBytes, &FusionKey::format, &FusionKey::topology,
                         &FusionKey::stride, &FusionKey::capacity}) {
        auto changed = key;
        ++(changed.*field);
        assert(!accepts(changed));
      }
      assert(!run.accepts(key, 16 + bytes, address + bytes, count, 74));
      assert(!run.accepts(key, 20 + bytes, address + bytes, count, 73));
      assert(!run.accepts(key, 16 + bytes, address + bytes - 4, count, 73));
    }
    assert(run.publish(count));
    independent += (count + step - 1) / step;
    OrderedReuse reuse{run.resource};
    bool ok = encode(run.total, true, run.offset, mb_stride, [&](Chunk chunk, uint64_t offset) {
      assert(offset == 16 && chunk.base == passes * step && passes < maxPasses);
      assert(reuse.accept(73) && !reuse.accept(74));
      chunk.fused = true;
      run.bind(chunk);
      assert(chunk.shared_plan && chunk.scratch == run.cursor + sizeof(rows));
      plans += !chunk.base;
      chunks[passes++] = chunk;
      return true;
    }, cap, true, run.cursor, true, false, previous);
    run.resource = reuse.id;
    assert(ok && plans == 1 && passes == (run.total + step - 1) / step);
    assert(rows[33].first == run.total && rows[33].x == planGroups(run.total));
  };
  for (uint i = 0; i < 12; ++i) append(20000);
  assert(independent == 36 && passes == 30 && run.total == 240000);
  auto replay = [&](uint mode, uint used, bool counted) {
    auto width = [=](uint i) {
      if (mode == 0) return 1u;
      if (mode == 1) return 4u;
      if (mode == 2) return 1u + (i * 2654435761u >> 30);
      if (mode == 3) return 0u;
      if (mode == 4) return (i % 20000 == 19999) ? 4u : 0u;
      if (mode == 5) return i < step || i >= 2 * cap ? 4u : 0u;
      if (mode >= 7) return i % mb_group == 0 && i / mb_group < mode + 121 ? 1u : 0u;
      return i % 5 ? 1u : 0u;
    };
    Image expected, actual;
    uint separate = 0, filled = 0;
    for (uint i = 0; i < used; ++i) {
      uint w = width(i);
      args[i].draw_indexed = {w == 1 ? 1u : w == 2 ? 6u : w == 3 ? 4u : 8u,
                              1, w < 3 ? 0u : (1u << 30) - 2, 0, 0};
      if (!w) {
        if (i % 2) args[i].draw_indexed.instance_count = 0;
        else args[i].draw_indexed.index_count_per_instance = 0;
      }
      if (i % 20000 == 0 || w > cap - filled) filled = 0;
      if (!filled && w) ++separate;
      filled += w;
      for (uint j = 0; j < w; ++j) expected.blend(4 * i + j + 1);
    }
    uint raw = used;
    mullion_render_command_data data{42, 16, 32, 1, limit, reinterpret_cast<char *>(args), states, {},
                                    rows, cap, 0, limit, counted ? &raw : &rows[33].first, 3};
    assert(chunk_remaining(data) == used);
    build_plan(data, used, rows[33].x);
    assert(rows[33].first == run.total && rows[33].x == planGroups(run.total));
    assert(rows[32].baseSlot == expected.draws && rows[32].remaining == used);
    if (mode == 7 && used == 240000) assert(rows[0].x == 128);
    if (mode == 8 && used == 240000) assert(rows[0].x == 1875);
    PlanTicket early{rows, false, true}, late{rows, false, true}, delayed{rows, false, true};
    uint polls = 0;
    uint skipped = 0, blocks = 0, groups = rows[33].x;
    for (uint p = 0; p < passes; ++p) {
      const auto &chunk = chunks[p];
      auto &row = rows[p];
      data.chunk_cursor = &row;
      data.chunk_base = chunk.base;
      data.max_count = chunk.total - chunk.base;
      assert(mb_planned(data) && chunk_count(data) == row.limit && row.limit <= used - row.first);
      bool skip = early.skip(rows, p, chunk.total, [] { return true; });
      assert(!late.skip(rows, p, chunk.total, [&] { ++polls; return false; }));
      assert(delayed.skip(rows, p, chunk.total, [=] { return p >= 9; }) == (p >= 12 && !row.length));
      assert(skip == (p && !row.length));
      skipped += skip;
      groups += row.x;
      if (!row.length) continue;
      ++blocks;
      uint slot = 0;
      for (uint g = 0; g < row.x; ++g) {
        uint local = 0, start = mb_fill_index(data, g * mb_group);
        for (uint i = start; i < start + mb_group; ++i) {
          assert(i == mb_fill_index(data, g * mb_group + i - start));
          uint w = mb_absolute_width(data, i, row.first + row.limit);
          local += w;
          if (!w || i < row.first || i >= row.first + row.limit) continue;
          assert(w == width(i) && mb_planned_slot(data, i, local, w) == slot && slot + w <= cap);
          for (uint j = 0; j < w; ++j) actual.blend(4 * i + j + 1);
          slot += w;
        }
      }
      assert(slot == row.length);
    }
    assert(polls == 9 && blocks == rows[32].first && passes - skipped == (blocks ? blocks : 1));
    assert(expected.hash == actual.hash && expected.draws == actual.draws);
    for (uint i = 0; i < 4096; ++i) assert(expected.pixels[i] == actual.pixels[i]);
    assert(states[limit / (2 * MB_ICB_GROUP) + MB_ICB_GROUP] == 0xdeadbeef);
    if (!counted && used == 240000)
      printf("fuse mode=%u separateActive=%u fusedActive=%u early=%u late=%u groupsLate=%u slots=%u\n",
             mode, separate, blocks, passes - skipped, passes, groups, actual.draws);
    ++cases;
  };
  uint counts[] = {0, 1, 127, 128, 129, step, cap + 1, 239999};
  for (uint mode = 0; mode < 9; ++mode) {
    replay(mode, run.total, false);
    for (uint n : counts) replay(mode, n, true);
  }
  append(limit - run.total);
  assert(passes == maxPasses && !run.publish(1));
  replay(1, limit, false);
  printf("fusionCases=%u maxPasses=%u controlBytes=%zu\n", cases, passes, fusionBytes(limit));
}
