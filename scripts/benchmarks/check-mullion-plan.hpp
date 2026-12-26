#pragma once

static void build_plan(mullion_render_command_data &data, uint used, uint groups) {
  for (uint g = groups; g-- > 0;) {
    if (g >= mullion::icb::planGroups(used)) continue;
    for (uint k = 0; k < 4; k += 2) {
      uint tile = 4 * g + k, first = tile * mb_group;
      if (first >= used) break;
      uint a = 0, b = 0;
      for (uint lane = 0; lane < mb_group; ++lane) {
        a += mb_absolute_width(data, first + lane, used);
        b += mb_absolute_width(data, first + mb_group + lane, used);
      }
      data.chunk_states[tile / 2] = mb_pair(a, b);
    }
  }
  mb_layout(data, used);
}

#include "check-mullion-adaptive.hpp"
#include "check-mullion-fusion.hpp"

static void check_plan() {
  using namespace mullion::icb;
  constexpr uint maxDraws = 524288;
  static d3d12_arguments args[maxDraws];
  uint states[maxDraws / (2 * MB_ICB_GROUP)];
  StreamCursor rows[maxPasses + 1]{};
  static_assert(planBytes(240000) == 4808 && planBytes(maxDraws) == 9248);
  static_assert(planGroups(0) == 1 && planGroups(513) == 2 && planGroups(240000) == 469);
  static_assert(!mayBeEmpty(7, 240000, 32768, false) && mayBeEmpty(8, 240000, 32768, false));
  static_assert(mayBeEmpty(1, 240000, 32768, true) && !mayBeEmpty(0, 240000, 32768, true));
  auto reject = [](Chunk, uint64_t) { assert(false); return false; };
  assert(!encode(240000, true, 0, 20, reject, 32768, true, 0, true));
  assert(!encode(240000, true, 0, 20, reject, 32768, true, UINT64_MAX - planBytes(240000) + 1, true));
  uint cases = 0;
  const uint totals[] = {240000, 262145, maxDraws};
  for (uint total : totals) {
    for (uint cap = streamCapacity(total); cap <= MB_ICB_MIN_SLOTS; cap *= 2) {
      const uint counts[] = {UINT32_MAX, 0, 1, 127, 128, 129, 511, 512, 513, cap - 1, cap, cap + 1, total - 1, total};
      for (uint mode = 0; mode < 4; ++mode) {
        auto width = [=](uint i) {
          if (!mode) return 1u;
          if (mode == 1) return 4u;
          if (mode == 2) return 1u + (i * 2654435761u >> 30);
          return i % cap == cap - 1 ? 4u : 1u;
        };
        for (uint i = 0; i < total; ++i) {
          uint w = width(i);
          args[i].draw_indexed = {w == 1 ? 1u : w == 2 ? 6u : w == 3 ? 4u : 8u,
                                  1, w < 3 ? 0u : (1u << 30) - 2, 0, 0};
        }
        for (uint raw : counts) {
          mullion_render_command_data data{42, 16, 32, 1, cap, reinterpret_cast<char *>(args),
                                          states, {}, rows, cap, 0, total, raw == total ? nullptr : &raw, 1};
          uint used = chunk_remaining(data);
          assert(used == min(raw, total));
          Image expected, actual;
          for (uint i = 0; i < used; ++i)
            for (uint j = 0; j < width(i); ++j)
              expected.blend(4 * i + j + 1);
          build_plan(data, used, planGroups(total));
          const auto &summary = rows[maxPasses];
          assert(summary.remaining == used && summary.limit == total && summary.baseSlot == expected.draws);
          PlanTicket early{rows}, delayed{rows}, late{rows};
          uint visited = 0, blocks = 0, fills = 0, passes = 0, skipped = 0, polls = 0;
          bool valid = encode(total, true, 0, 20, [&](Chunk chunk, uint64_t offset) {
            uint p = passes++;
            assert(chunk.planned && !offset && chunk.cursor == 4096 + p * sizeof(StreamCursor));
            assert(chunk.scratch == 4096 + cursorBytes);
            data.chunk_cursor = rows + p;
            data.chunk_base = chunk.base;
            data.max_count = chunk.count;
            const auto &row = rows[p];
            assert(row.first == visited && row.remaining == used - visited && row.baseSlot == actual.draws);
            uint required = 0;
            while (visited < used && width(visited) <= cap - required)
              required += width(visited++);
            assert(row.length == required && row.limit == visited - row.first && chunk_count(data) == row.limit);
            assert(row.x && row.y == 1 && row.z == 1);
            bool emptyTail = p && !required;
            auto plan = mayBeEmpty(p, total, cap, data.max_count_buffer != nullptr) ? rows : nullptr;
            assert(!emptyTail || plan);
            assert(!late.skip(plan, p, total, [] { return false; }));
            assert(!early.skip(rows + 1, p, total, [] { assert(false); return true; }));
            assert(early.skip(plan, p, total, [&] { ++polls; return true; }) == emptyTail);
            assert(delayed.skip(plan, p, total, [=] { return p >= 12; }) == (emptyTail && p >= 12));
            assert(!emptyPlannedBlock(rows, p, total + 1));
            skipped += emptyTail;
            if (!required) {
              assert(row.x == 1);
              return true;
            }
            ++blocks;
            fills += row.x;
            uint slot = 0;
            for (uint g = 0; g < row.x; ++g) {
              uint local = 0, first = (row.first / mb_group + g) * mb_group;
              assert(first < visited);
              for (uint i = first; i < first + mb_group; ++i) {
                uint w = mb_absolute_width(data, i, visited);
                local += w;
                if (i < row.first || i >= visited) continue;
                assert(mb_source(data, i - row.first) == i && w == width(i));
                assert(mb_planned_slot(data, i, local, w) == slot);
                for (uint j = 0; j < w; ++j) actual.blend(4 * i + j + 1);
                slot += w;
              }
            }
            assert(slot == row.length);
            return true;
          }, cap, true, 4096, true);
          assert(valid && visited == used && blocks == summary.first && polls == 1);
          assert(passes - skipped == (blocks ? blocks : 1) && actual.hash == expected.hash && actual.draws == expected.draws);
          for (uint i = 0; i < 4096; ++i) assert(actual.pixels[i] == expected.pixels[i]);
          if (total == 240000 && raw == UINT32_MAX && mode < 3)
            printf("v6 mode=%u capacity=%u planGroups=%u fillGroups=%u earlyPasses=%u latePasses=%u earlyGroups=%u lateGroups=%u\n",
                   mode, cap, planGroups(total), fills, passes - skipped, passes,
                   planGroups(total) + fills, planGroups(total) + fills + skipped);
          ++cases;
        }
      }
    }
  }
  check_adaptive(args);
  check_fusion(args);
  printf("planCases=%u maxControlBytes=%zu\n", cases, planBytes(maxDraws));
}
