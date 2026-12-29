#pragma once

#include <algorithm>
#include <cstdint>
#include <iterator>
#include <variant>
#include <vector>

inline uint64_t mb_texture_budget(uint64_t ceiling, uint64_t budget, uint64_t allocated) {
  const auto room = budget - std::min(budget, allocated);
  return std::min(ceiling, room / 8);
}

template <typename Queue, typename Execute>
void mb_collect_submissions(Queue &held, Execute &batch, std::vector<char> &boundaries) {
  size_t end = 1, lists = batch.recorded.size(), allocators = batch.allocators.size();
  if (!batch.checks) {
    for (; end < held.size(); ++end) {
      auto next = std::get_if<Execute>(&held[end]);
      if (!next || next->checks)
        break;
      if (!next->recorded.empty()) {
        lists += next->recorded.size();
        allocators += next->allocators.size();
      }
    }
  }
  boundaries.assign(lists, 0);
  if (end == 1)
    return;
  batch.recorded.reserve(lists);
  batch.allocators.reserve(allocators);
  for (size_t i = 1; i < end; ++i) {
    auto &next = std::get<Execute>(held[i]);
    if (next.recorded.empty())
      continue;
    boundaries[batch.recorded.size()] = 1;
    batch.recorded.insert(batch.recorded.end(), next.recorded.begin(), next.recorded.end());
    batch.allocators.insert(batch.allocators.end(), std::make_move_iterator(next.allocators.begin()),
                            std::make_move_iterator(next.allocators.end()));
  }
  held.erase(held.begin() + 1, held.begin() + end);
}
