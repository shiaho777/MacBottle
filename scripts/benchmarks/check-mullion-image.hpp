#pragma once
#include <cstdint>

struct Image {
  uint32_t pixels[4096]{};
  uint64_t hash = 1469598103934665603ull;
  uint32_t draws = 0;

  void blend(uint32_t token) {
    if (!token)
      return;
    const uint32_t value = token * 2654435761u;
    uint32_t &pixel = pixels[((token - 1) / 4) % 4096];
    uint32_t alpha = value >> 24;
    uint32_t blended = 0;
    for (unsigned shift = 0; shift < 24; shift += 8) {
      uint32_t src = (value >> shift) & 255, dst = (pixel >> shift) & 255;
      blended |= ((src * alpha + dst * (255 - alpha) + 127) / 255) << shift;
    }
    pixel = blended;
    hash = (hash ^ token) * 1099511628211ull;
    draws++;
  }
};
