#pragma once
#include <stdint.h>

#define MB_ICB_MIN_SLOTS 65536u
#define MB_ICB_STREAM_SLOTS 32768u
#define MB_ICB_GROUP 128u

static inline int mb_icb_managed_count(uint64_t capacity, int chunks) {
  return capacity >= (chunks ? MB_ICB_STREAM_SLOTS : MB_ICB_MIN_SLOTS);
}

static inline uint64_t mb_chunk_room(uint64_t physical, uint64_t live) {
  uint64_t limit = physical / 48;
  if (limit > (512ull << 20))
    limit = 512ull << 20;
  return limit > live ? limit - live : 0;
}

static inline uint32_t mb_chunk_capacity(uint64_t pressure, uint64_t available) {
  if (pressure != 1 || available <= (3ull << 30))
    return 0;
  if (available < (5ull << 30))
    return MB_ICB_MIN_SLOTS;
  return available < (9ull << 30) ? 131072u : 262144u;
}

static inline uint64_t mb_icb_room(uint64_t physical, uint64_t recommended, uint64_t allocated,
                                   uint64_t available, uint64_t pressure) {
  uint64_t gpu = recommended / 10 * 7;
  uint64_t reserve = physical / 8;
  if (gpu > physical / 2)
    gpu = physical / 2;
  if (reserve < (2ull << 30))
    reserve = 2ull << 30;
  if (pressure != 1 || gpu <= allocated || available <= reserve)
    return 0;
  return gpu - allocated < available - reserve ? gpu - allocated : available - reserve;
}
