#include "d3d12_queue_watch.hpp"
#include <cassert>
#include <chrono>

using namespace std::chrono_literals;

struct Clock {
  static inline std::chrono::milliseconds time{};
  static auto now() { return time; }
};

int main() {
  unsigned sequence = 1, warnings = 0, polls = 0;
  auto start = Clock::now();
  auto run = [&](auto delay, auto sleep) {
    auto current = sequence;
    return mullion::GpuWaitExpired<Clock>(
        10s, delay, [&] { return current != sequence; }, sleep, [&] { ++warnings; },
        [&] {
          ++polls;
          return true;
        }, start);
  };
  bool expired = run(0ms, [&](auto remaining) {
    assert(remaining == 10s);
    sequence = 4096;
    start = 9800ms;
    Clock::time += remaining;
  });
  assert(!expired && warnings == 0 && polls == 0);
  expired = run(0ms, [&](auto remaining) {
    assert(remaining == 9800ms);
    Clock::time += remaining;
  });
  assert(!expired && Clock::time == 19800ms && warnings == 1 && polls == 0);
  start = Clock::time;
  Clock::time += 80ms;
  expired = run(100ms, [&](auto remaining) {
    assert(remaining == 20ms);
    Clock::time += remaining;
  });
  assert(expired && warnings == 1 && polls == 1);
  start = Clock::time;
  expired = run(100ms, [&](auto remaining) {
    Clock::time += remaining;
    ++sequence;
  });
  assert(!expired && warnings == 1 && polls == 1);
}
