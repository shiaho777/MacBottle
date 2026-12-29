#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <utility>

template <class Function, class Mutex>
class MBRecentShaders {
  using Value = std::shared_ptr<const Function>;
  using Slots = std::array<Value, 16>;
  Slots recent{};
  Mutex mutex;
  unsigned next = 0;
  std::atomic<bool> populated{false};

public:
  bool active() const {
    return populated.load(std::memory_order_acquire);
  }

  void clear() {
    if (!active())
      return;
    Slots released{};
    std::lock_guard lock(mutex);
    released.swap(recent);
    next = 0;
    populated.store(false, std::memory_order_release);
  }

  void retain(Value value, uint64_t bytes) {
    if (!value || !bytes || bytes > (256u << 10))
      return;
    std::lock_guard lock(mutex);
    recent[next].swap(value);
    next = (next + 1) % recent.size();
    populated.store(true, std::memory_order_release);
  }
};
