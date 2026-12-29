#include "mullion-p4.hpp"
#include "mullion-recent-shaders.hpp"
#include "mullion-shader-cache.hpp"
#include <array>
#include <barrier>
#include <cassert>
#include <deque>
#include <thread>

static void functions() {
  MBShaderCache<unsigned, unsigned, std::mutex> cache;
  std::atomic<unsigned> calls = 0;
  std::array<std::shared_ptr<const unsigned>, 12> outputs;
  std::vector<std::thread> threads;
  std::barrier start(int(outputs.size()));
  std::barrier simultaneous(2);
  for (unsigned i = 0; i < outputs.size(); ++i) {
    threads.emplace_back([&, i] {
      start.arrive_and_wait();
      outputs[i] = cache.get(i % 2, [&] {
        ++calls;
        simultaneous.arrive_and_wait();
        return std::make_shared<unsigned>(i % 2);
      });
    });
  }
  for (auto &thread : threads)
    thread.join();
  assert(calls == 2);
  for (unsigned i = 0; i < outputs.size(); ++i)
    assert(outputs[i] == outputs[i % 2] && *outputs[i] == i % 2);
  std::weak_ptr<const unsigned> released = outputs.front();
  outputs.fill(nullptr);
  assert(released.expired());
  assert(!cache.get(0, [] { return std::shared_ptr<unsigned>(); }));
  auto recovered = cache.get(0, [] { return std::make_shared<unsigned>(7); });
  assert(recovered && *recovered == 7);
  try {
    cache.get(1, []() -> std::shared_ptr<unsigned> { throw 1; });
    assert(false);
  } catch (int) {}
  assert(cache.get(1, [] { return std::make_shared<unsigned>(2); }));
}

static void submissions() {
  struct Execute {
    std::vector<int> recorded;
    std::vector<std::shared_ptr<int>> allocators{};
    bool checks = false;
  };
  using Held = std::variant<std::monostate, Execute, int>;
  std::vector<char> boundaries;
  auto allocator = std::make_shared<int>(1);
  std::deque<Held> held = {std::monostate{}, Execute{{2, 3}, {allocator}}, Execute{}, Execute{{4}}, 42, Execute{{5}}};
  Execute first{{0, 1}};
  mb_collect_submissions(held, first, boundaries);
  assert((first.recorded == std::vector<int>{0, 1, 2, 3, 4}));
  assert((boundaries == std::vector<char>{0, 0, 1, 0, 1}));
  assert(first.allocators[0] == allocator && allocator.use_count() == 2);
  assert(held.size() == 3 && std::get<int>(held[1]) == 42);
  assert(std::holds_alternative<std::monostate>(held[0]));
  held = {std::monostate{}, Execute{{2}, {}, true}, Execute{{3}}};
  mb_collect_submissions(held, first, boundaries);
  assert(held.size() == 3 && boundaries == std::vector<char>(5, 0));
  first.checks = true;
  std::get<Execute>(held[1]).checks = false;
  mb_collect_submissions(held, first, boundaries);
  assert(held.size() == 3);
}

static void recentFunctions() {
  MBShaderCache<unsigned, unsigned, std::mutex> shaders;
  MBRecentShaders<unsigned, std::mutex> recent;
  unsigned builds = 0;
  auto load = [&](unsigned key, uint64_t bytes) {
    return shaders.get(key, [&] {
      ++builds;
      auto function = std::make_shared<unsigned>(key);
      recent.retain(function, bytes);
      return function;
    });
  };
  for (unsigned i = 0; i < 256; ++i)
    assert(*load(i % 16, 256u << 10) == i % 16);
  assert(builds == 16 && recent.active());
  auto held = load(1, 8);
  std::weak_ptr<const unsigned> first = load(0, 8);
  load(16, 8);
  assert(first.expired() && builds == 17);
  recent.clear();
  assert(!recent.active() && load(1, 8) == held && builds == 17);
  std::weak_ptr<const unsigned> large = load(22, (256u << 10) + 1);
  assert(large.expired() && !recent.active());
  assert(*load(0, 8) == 0 && builds == 19);
  std::vector<std::thread> workers;
  for (unsigned i = 0; i < 6; ++i)
    workers.emplace_back([&, i] {
      for (unsigned n = 0; n < 512; ++n) {
        recent.retain(std::make_shared<unsigned>(n), 8);
        if ((n + i) % 13 == 0)
          recent.clear();
      }
    });
  for (auto &worker : workers)
    worker.join();
  recent.clear();
  assert(!recent.active() && *held == 1);
}

int main() {
  functions();
  recentFunctions();
  submissions();
  assert(mb_texture_budget(128, 2048, 1024) == 128);
  assert(mb_texture_budget(128, 2048, 1792) == 32);
  assert(mb_texture_budget(128, 2048, 2048) == 0);
  assert(mb_texture_budget(128, 2048, UINT64_MAX) == 0);
}
