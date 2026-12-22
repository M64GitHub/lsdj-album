// gbprof: profile a ROM headless - CPU cycles per instruction address, or the
// last 4096 instructions before the first jump into $0000-$003F (a crash).
// Part of lsdj-album (development tool). Links the Gambatte core from the
// lsdpack submodule with a patched copy of cpu.cpp (tools/gbshot/patch_cpu.py).
// SPDX-License-Identifier: GPL-2.0-or-later
// usage: gbprof rom.gb total from to [BUTTON:frame ...] > prof.txt
//   cycles spent at each PC while frames [from, to) run: "PC cycles" lines
//   GBPROF_TRACE=1: instead, the PCs before the first execution below $0040
//   GBPROF_TICKS=1: instead, the cycle count of each timer ISR start (music tick)
//   GBPROF_RANGES=FILE: instead, one line per frame with the cycles spent in each
//     of FILE's address ranges ("first last" per line, hex) - see drops.py
#include "gambatte.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

unsigned g_tick_irq_address = 0x48;  // lsdpack's tick hook (unused here)
namespace gambatte {
extern unsigned long long g_prof[65536];
extern bool g_prof_on;
extern unsigned short g_ring[4096];
extern unsigned g_ring_i;
extern unsigned long g_ticks[];
extern unsigned g_nticks;
}
using namespace gambatte;

struct Pad : InputGetter { unsigned state = 0; unsigned operator()() override { return state; } };
static void noop_write(char, char, unsigned long) {}
static void noop_lcd() {}

int main(int argc, char** argv) {
    if (argc < 5) { fprintf(stderr, "usage: gbprof rom.gb total from to [BUTTON:frame ...]\n"); return 1; }
    GB gb; Pad pad;
    long total = atol(argv[2]), from = atol(argv[3]), to = atol(argv[4]);
    struct Ev { unsigned btn; long frame; }; std::vector<Ev> evs;
    for (int i = 5; i < argc; ++i) {
        std::string a = argv[i]; size_t c = a.find(':'); std::string b = a.substr(0, c);
        unsigned m = b == "A" ? 1 : b == "B" ? 2 : b == "SELECT" ? 4 : b == "START" ? 8 :
                     b == "RIGHT" ? 16 : b == "LEFT" ? 32 : b == "UP" ? 64 : b == "DOWN" ? 128 : 0;
        evs.push_back({m, atol(a.c_str() + c + 1)});
    }
    gb.setInputGetter(&pad); gb.setWriteHandler(noop_write); gb.setLcdHandler(noop_lcd);
    if (gb.load(argv[1], GB::FORCE_DMG)) { fprintf(stderr, "load failed\n"); return 1; }
    std::vector<uint_least32_t> video(160 * 144), audio(35112 + 2064);
    long frame = 0; unsigned long long clk = 0;
    struct Range { unsigned a, b; unsigned long long last; }; std::vector<Range> ranges;
    if (const char* f = getenv("GBPROF_RANGES")) {
        FILE* in = fopen(f, "r"); unsigned a, b;
        while (in && fscanf(in, "%x %x", &a, &b) == 2) ranges.push_back({a & 0xffff, b & 0xffff, 0});
        if (in) fclose(in);
        if (ranges.empty()) { fprintf(stderr, "no ranges in %s\n", f); return 1; }
    }
    while (frame < total) {
        pad.state = 0;
        for (auto& e : evs) if (frame >= e.frame && frame < e.frame + 6) pad.state |= e.btn;
        g_prof_on = frame >= from && frame < to;
        size_t samples = 35112;
        gb.runFor(video.data(), 160, audio.data(), samples);
        clk += samples; frame = clk / 35112;
        if (g_prof_on && !ranges.empty()) {
            for (auto& r : ranges) {
                unsigned long long sum = 0;
                for (unsigned pc = r.a; pc <= r.b; ++pc) sum += g_prof[pc];
                printf("%llu ", sum - r.last); r.last = sum;
            }
            printf("\n");
        }
    }
    if (!ranges.empty()) return 0;
    if (getenv("GBPROF_TICKS")) {
        for (unsigned k = 0; k < g_nticks; ++k) printf("%lu\n", g_ticks[k]);
        return 0;
    }
    if (getenv("GBPROF_TRACE")) {
        for (unsigned k = 0; k < 4096; ++k) printf("%04X\n", g_ring[(g_ring_i + k) & 4095]);
        return 0;
    }
    for (int pc = 0; pc < 65536; ++pc) if (g_prof[pc]) printf("%04X %llu\n", pc, g_prof[pc]);
    return 0;
}
