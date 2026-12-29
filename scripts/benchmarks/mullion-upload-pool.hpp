#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <mutex>
#include <utility>

template <class Storage, class Mutex>
class MBUploadPool {
  static constexpr uint64_t capacity = 8ull << 20;
  static constexpr size_t slots = 8;
  struct Entry {
    Storage allocation{};
    uint64_t length = 0, at = 0;
  };
  std::array<Entry, slots> entries{};
  Mutex lock;
  uint64_t bytes = 0;
  std::atomic<uint64_t> oldest{0};

  void refresh() {
    uint64_t first = 0;
    for (auto &entry : entries)
      if (entry.length && (!first || entry.at < first))
        first = entry.at;
    oldest.store(first, std::memory_order_relaxed);
  }

public:
  static constexpr uint64_t lifetime = 250;

  static bool eligible(uint64_t length) {
    return length >= (64u << 10) && length <= (2u << 20) && !(length & 65535);
  }

  uint64_t first() const { return oldest.load(std::memory_order_relaxed); }

  template <class Account>
  bool put(Storage allocation, uint64_t length, uint64_t now, Account account) {
    if (!allocation || !eligible(length) || !now)
      return false;
    std::lock_guard guard(lock);
    if (length > capacity - bytes)
      return false;
    for (auto &entry : entries) {
      if (entry.length)
        continue;
      entry = {std::move(allocation), length, now};
      bytes += length;
      account(int64_t(length));
      refresh();
      return true;
    }
    return false;
  }

  template <class Account>
  Storage take(uint64_t length, Account account) {
    if (!first())
      return {};
    std::lock_guard guard(lock);
    for (auto &entry : entries) {
      if (!entry.length || entry.length != length)
        continue;
      auto result = std::move(entry.allocation);
      entry.length = 0;
      bytes -= length;
      account(-int64_t(length));
      refresh();
      return result;
    }
    return {};
  }

  template <class Account>
  void trim(uint64_t now, uint64_t age, Account account) {
    auto at = first();
    if (!at || (age && (now < at || now - at < age)))
      return;
    std::array<Storage, slots> released{};
    size_t count = 0;
    std::lock_guard guard(lock);
    for (auto &entry : entries) {
      if (!entry.length || (age && (now < entry.at || now - entry.at < age)))
        continue;
      released[count++] = std::move(entry.allocation);
      bytes -= entry.length;
      account(-int64_t(entry.length));
      entry.length = 0;
    }
    refresh();
  }
};
