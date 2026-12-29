#pragma once

#include <atomic>
#include <memory>
#include <mutex>
#include <unordered_map>

template <class Key, class Function, class Mutex>
class MBShaderCache {
  using Value = std::shared_ptr<const Function>;
  struct Job {
    Value value;
    std::atomic<bool> ready{false};
  };
  struct Entry {
    std::weak_ptr<const Function> cached;
    std::shared_ptr<Job> building;
  };

  Mutex mutex;
  std::unordered_map<Key, Entry> entries;

  struct Completion {
    MBShaderCache &owner;
    const Key &key;
    Job &job;

    ~Completion() {
      {
        std::lock_guard lock(owner.mutex);
        auto entry = owner.entries.find(key);
        if (job.value) {
          entry->second.cached = job.value;
          entry->second.building.reset();
        } else {
          owner.entries.erase(entry);
        }
      }
      job.ready.store(true, std::memory_order_release);
      job.ready.notify_all();
    }
  };

public:
  template <class Build>
  Value get(const Key &key, Build build) {
    std::shared_ptr<Job> job;
    {
      std::unique_lock lock(mutex);
      auto &entry = entries[key];
      if (auto cached = entry.cached.lock())
        return cached;
      if (entry.building) {
        job = entry.building;
        lock.unlock();
        job->ready.wait(false, std::memory_order_acquire);
        return job->value;
      }
      entry.building = job = std::make_shared<Job>();
    }
    Completion complete{*this, key, *job};
    job->value = build();
    return job->value;
  }
};
