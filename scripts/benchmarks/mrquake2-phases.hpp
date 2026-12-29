#pragma once

#include <windows.h>
#include <cstdio>

namespace ReplayPhases {
enum Section { Shader, Pipeline, Upload, Allocation, Flush, Retire, Close, Submit, Present, Advance, Wait, Count };

struct Sample {
    LONGLONG ticks[Count]{};
    unsigned calls[Count]{};
};

inline Sample samples[650];
inline unsigned current;

inline LONGLONG now() {
    LARGE_INTEGER value;
    QueryPerformanceCounter(&value);
    return value.QuadPart;
}

struct Span {
    Section section;
    LONGLONG start;
    explicit Span(Section section) : section(section), start(now()) {}
    ~Span() {
        auto &row = samples[current];
        row.ticks[section] += now() - start;
        ++row.calls[section];
    }
};

inline bool dump() {
    auto file = std::fopen("phases.csv", "wb");
    if (!file) return false;
    std::fprintf(file, "interval,shader,pipeline,upload,allocation,flush,retire,close,submit,present,advance,wait\n");
    for (unsigned i = 0; i <= current; ++i) {
        std::fprintf(file, "%u", i);
        for (unsigned k = 0; k < Count; ++k)
            std::fprintf(file, ",%lld/%u", samples[i].ticks[k], samples[i].calls[k]);
        std::fputc('\n', file);
    }
    return std::fclose(file) == 0;
}
}
