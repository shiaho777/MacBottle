#include "mullion-upload-pool.hpp"
#include <cassert>
#include <memory>
#include <thread>
#include <vector>

struct Item {
  std::atomic<bool> active = false;
};

int main() {
  using Pool = MBUploadPool<std::unique_ptr<Item>, std::mutex>;
  constexpr uint64_t unit = 1ull << 20;
  static_assert(Pool::lifetime == 250);
  Pool pool;
  int64_t total = 0;
  auto account = [&](int64_t delta) {
    total += delta;
    assert(total >= 0 && total <= 8 * int64_t(unit));
  };
  auto put = [&](uint64_t bytes, uint64_t at) {
    return pool.put(std::make_unique<Item>(), bytes, at, account);
  };
  assert(!put(0, 1) && !put(65535, 1) && !put(65537, 1) && !put(3 * unit, 1));
  assert(!pool.put({}, unit, 1, account));
  assert(!pool.take(unit, account));
  assert(put(unit, 10) && put(2 * unit, 11));
  assert(!pool.take(unit / 2, account));
  assert(pool.take(unit, account) && pool.first() == 11);
  assert(total == 2 * int64_t(unit));
  pool.trim(10, 250, account);
  pool.trim(260, 250, account);
  assert(pool.first() == 11);
  pool.trim(261, 250, account);
  assert(!pool.first() && total == 0);
  for (int i = 0; i < 4; ++i)
    assert(put(2 * unit, 1));
  assert(!put(65536, 1));
  pool.trim(1, 0, account);
  for (int i = 0; i < 8; ++i)
    assert(put(65536, 1));
  assert(!put(65536, 1));
  pool.trim(1, 0, account);
  std::vector<std::thread> workers;
  for (int i = 0; i < 6; ++i)
    workers.emplace_back([&] {
      for (int j = 1; j < 2500; ++j) {
        auto item = pool.take(unit, account);
        if (!item)
          item = std::make_unique<Item>();
        assert(!item->active.exchange(true));
        item->active = false;
        pool.put(std::move(item), unit, j, account);
        if (j % 51 == 0)
          pool.trim(j, 0, account);
      }
    });
  for (auto &worker : workers)
    worker.join();
  pool.trim(0, 0, account);
  assert(total == 0 && !pool.first());
}
