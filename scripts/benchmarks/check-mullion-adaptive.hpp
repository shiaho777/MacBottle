#pragma once

static void check_adaptive(d3d12_arguments *args) {
  using namespace mullion::icb;
  static_assert(streamBytes(240000, 32768, true, true) == 4840);
  static_assert(streamBytes(524288, 65536, true, true) == 9280);
  static_assert(streamBytes(16385, 32768, true, true) == 2120);
  auto reject = [](Chunk, uint64_t) { assert(false); return false; };
  assert(!encode(240000, true, 0, 20, reject, 32768, true, 4096, false, true));
  assert(!encode(240000, true, 0, 20, reject, 32768, true, UINT64_MAX - 4839, true, true));
  StreamCursor rows[maxPasses + 2]{};
  uint states[2049]{};
  uint simple = 0, complex = 0, misses = 0;
  const uint totals[] = {16385, 240000, 262145, 524288};
  for (uint total : totals) {
    uint cap = streamCapacity(total);
    uint words = (streamBytes(total, cap, true, true) - sizeof(rows)) / sizeof(uint);
    states[words] = 0xdeadbeef;
    const uint counts[] = {total, 0, 1, 127, 128, 129, cap / 4, cap / 4 + 1, cap - 1, cap, cap + 1, total - 1, UINT32_MAX};
    for (uint mode = 0; mode < 6; ++mode) {
      bool adversarial = mode >= 4;
      if (adversarial && total != 240000) continue;
      auto width = [=](uint i) {
        if (!mode) return 1u;
        if (mode == 1) return 4u;
        if (mode == 2) return 1u + (i * 2654435761u >> 30);
        if (mode == 3) return i % cap == cap - 1 ? 4u : 1u;
        uint lane = ((i + 1) * mb_group - 1) / total;
        return (i == mb_sample_index(lane, total)) == (mode == 4) ? 1u : 4u;
      };
      for (uint i = 0; i < total; ++i) {
        uint w = width(i);
        args[i].draw_indexed = {w == 1 ? 1u : w == 2 ? 6u : w == 3 ? 4u : 8u,
                                1, w < 3 ? 0u : (1u << 30) - 2, 0, 0};
      }
      for (uint raw : counts) {
        if (adversarial && raw != total) continue;
        mullion_render_command_data data{42, 16, 32, 1, min(total, cap), reinterpret_cast<char *>(args),
                                        states, {}, rows, cap, 0, total, raw == total ? nullptr : &raw, 2};
        uint used = chunk_remaining(data), sum = 0;
        for (uint lane = 0; lane < mb_group; ++lane) {
          if (used >= mb_group) assert(mb_sample_index(lane, used) < used);
          sum += mb_probe(data, lane, used);
        }
        bool planned = mb_choose(data, used, sum);
        assert(planned == mb_planned(data));
        const auto &grid = rows[maxPasses + 1];
        assert(grid.x == (planned ? planGroups(used) : 1) && grid.y == 1 && grid.z == 1);
        if (used <= cap / 4 || !mode || mode == 3) assert(!planned);
        if (used == 240000 && total == used) {
          assert(planned == (mode == 1 || mode == 2 || mode == 5));
          misses += adversarial;
        }
        if (planned) {
          ++complex;
          build_plan(data, used, grid.x);
        } else {
          ++simple;
          for (uint lane = 0; lane < mb_group; ++lane) mb_reset_stream(data, lane);
          for (uint i = 0; i < scanBytes(cap) / sizeof(uint); ++i) assert(!states[i]);
        }
        Image expected, actual;
        uint visited = 0, passes = 0, groups = 1 + grid.x;
        bool ok = encode(total, true, 0, 20, [&](Chunk chunk, uint64_t offset) {
          uint p = passes++;
          assert(!offset && chunk.adaptive && chunk.planned && chunk.scratch == 4096 + sizeof(rows));
          data.chunk_cursor = rows + p;
          data.chunk_base = chunk.base;
          data.max_count = chunk.count;
          auto &row = rows[p];
          assert(mb_planned(data) == planned && row.first == visited && row.remaining == used - visited);
          assert(row.x && row.y == 1 && row.z == 1);
          groups += row.x;
          uint required = 0;
          while (visited < used && width(visited) <= cap - required) {
            for (uint j = 0; j < width(visited); ++j) expected.blend(4 * visited + j + 1);
            required += width(visited++);
          }
          uint n = chunk_count(data), slot = 0;
          uint start = planned ? row.first / mb_group * mb_group : row.first;
          uint end = row.first + n;
          if (!planned) {
            uint active = mb_groups(data, row.x, 0);
            assert(row.x == (active ? active : 1));
          } else {
            assert(row.length == required && end == visited);
          }
          uint prefix = 0, local = 0;
          for (uint i = start; i < end; ++i) {
            if (!(i % mb_group)) local = 0;
            uint w = mb_absolute_width(data, i, end);
            local += w;
            if (i < row.first) continue;
            uint at = planned ? mb_planned_slot(data, i, local, w) : mb_place(data, i - row.first, n, prefix, w);
            prefix += w;
            if (at == cap) continue;
            assert(i < visited && at == slot && w == width(i));
            for (uint j = 0; j < w; ++j) actual.blend(4 * i + j + 1);
            slot += w;
          }
          if (!planned) {
            if (n) mb_finish(data, (n + mb_group - 1) / mb_group);
            assert(data.execution_range.y == required);
          }
          assert(slot == required && states[words] == 0xdeadbeef);
          return true;
        }, cap, true, 4096, true, true);
        assert(ok && visited == used && expected.draws == actual.draws && expected.hash == actual.hash);
        for (uint i = 0; i < 4096; ++i) assert(actual.pixels[i] == expected.pixels[i]);
        if (total == 240000 && ((raw == total && mode < 3) || (!mode && (raw == 0 || raw == 129))))
          printf("adaptive mode=%u used=%u path=v%u groups=%u passes=%u bytes=%zu\n", mode, used,
                 planned ? 6 : 5, groups, passes, streamBytes(total, cap, true, true));
      }
    }
  }
  assert(misses == 2);
  printf("adaptiveCases=%u stream=%u planned=%u forcedMispredictions=%u\n", simple + complex, simple, complex, misses);
}
