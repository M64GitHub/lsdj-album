// gbshot: run a Game Boy ROM headless (Gambatte, DMG mode), save screenshots, print audio level.
// Part of lsdj-album. Links the Gambatte core from the lsdpack submodule (GPL-2.0).
// SPDX-License-Identifier: GPL-2.0-or-later
// usage: gbshot rom.gb outdir total_frames shot1,shot2,... [BUTTON:frame ...] [--raw=FILE] [--wav=FILE] [--writes=FILE]
//   e.g. gbshot x.gb out 1200 60,600 A:300 B:900   (button held for 6 frames)
//   --raw=FILE  every frame as raw RGB24 160x144 (59.7275 fps), e.g. for ffmpeg
//   --wav=FILE  the Game Boy's audio as 48 kHz 16-bit stereo WAV
//   --writes=FILE  every sound register write: "cycle ffRR=VV" (cycle at 4194304 Hz),
//               for tools/gbshot/timing.py (the emulator also reports NR52-off clears)
//   shots may be "-" for none
#include "gambatte.h"
#include <zlib.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sys/stat.h>
#include <string>
#include <vector>

unsigned g_tick_irq_address = 0;  // lsdpack hook: never matches an IRQ vector here
static FILE* writes = nullptr;
static void on_write(char addr, char data, unsigned long cycle) {
    unsigned a = (unsigned char)addr;
    if (writes && a >= 0x10 && a <= 0x3f) fprintf(writes, "%lu ff%02x=%02x\n", cycle, a, (unsigned char)data);
}
static void noop_lcd() {}

struct Pad : gambatte::InputGetter {
    unsigned state = 0;
    unsigned operator()() override { return state; }
};

static void put32(std::vector<unsigned char>& v, unsigned x) {
    for (int i = 3; i >= 0; --i) v.push_back((x >> (8 * i)) & 255);
}
static void chunk(FILE* f, const char* type, const std::vector<unsigned char>& data) {
    std::vector<unsigned char> c; put32(c, data.size());
    c.insert(c.end(), type, type + 4); c.insert(c.end(), data.begin(), data.end());
    unsigned crc = crc32(0, c.data() + 4, c.size() - 4); put32(c, crc);
    fwrite(c.data(), 1, c.size(), f);
}
static void write_png(const std::string& path, const gambatte::uint_least32_t* px, int scale) {
    int w = 160 * scale, h = 144 * scale;
    std::vector<unsigned char> raw;
    for (int y = 0; y < h; ++y) {
        raw.push_back(0);
        for (int x = 0; x < w; ++x) {
            unsigned p = px[(y / scale) * 160 + (x / scale)];
            raw.push_back((p >> 16) & 255); raw.push_back((p >> 8) & 255); raw.push_back(p & 255);
        }
    }
    uLongf n = compressBound(raw.size()); std::vector<unsigned char> z(n);
    compress(z.data(), &n, raw.data(), raw.size()); z.resize(n);
    FILE* f = fopen(path.c_str(), "wb");
    fwrite("\x89PNG\r\n\x1a\n", 1, 8, f);
    std::vector<unsigned char> ihdr; put32(ihdr, w); put32(ihdr, h);
    ihdr.insert(ihdr.end(), {8, 2, 0, 0, 0});
    chunk(f, "IHDR", ihdr); chunk(f, "IDAT", z); chunk(f, "IEND", {});
    fclose(f);
}

int main(int argc, char** argv) {
    if (argc < 5) { fputs("usage: gbshot rom.gb outdir total_frames shots [BTN:frame...]\n", stderr); return 1; }
    std::string outdir = argv[2];
    mkdir(outdir.c_str(), 0755);  // ok if it exists
    long total = atol(argv[3]);
    std::vector<long> shots;
    if (strcmp(argv[4], "-") != 0)
        for (char* s = strtok(argv[4], ","); s; s = strtok(nullptr, ",")) shots.push_back(atol(s));
    struct Ev { unsigned btn; long frame; }; std::vector<Ev> evs;
    FILE* raw = nullptr; FILE* wav = nullptr;
    for (int i = 5; i < argc; ++i) {
        std::string a = argv[i];
        if (a.rfind("--raw=", 0) == 0) { raw = fopen(a.c_str() + 6, "wb"); continue; }
        if (a.rfind("--wav=", 0) == 0) { wav = fopen(a.c_str() + 6, "wb"); fwrite(std::string(44, '\0').data(), 1, 44, wav); continue; }
        if (a.rfind("--writes=", 0) == 0) { writes = fopen(a.c_str() + 9, "w"); continue; }
        size_t c = a.find(':');
        std::string b = a.substr(0, c); long fr = atol(a.c_str() + c + 1);
        unsigned m = b == "A" ? 1 : b == "B" ? 2 : b == "SELECT" ? 4 : b == "START" ? 8 :
                     b == "RIGHT" ? 16 : b == "LEFT" ? 32 : b == "UP" ? 64 : b == "DOWN" ? 128 : 0;
        evs.push_back({m, fr});
    }

    gambatte::GB gb; Pad pad;
    gb.setInputGetter(&pad); gb.setWriteHandler(on_write); gb.setLcdHandler(noop_lcd);
    if (gb.load(argv[1], gambatte::GB::FORCE_DMG)) { fprintf(stderr, "load failed\n"); return 1; }
    const unsigned long pal[4] = {0xE0F8D0, 0x88C070, 0x346856, 0x081820};  // DMG-ish greens
    for (int p = 0; p < 3; ++p)  // background, sprite palette 0, sprite palette 1
        for (int i = 0; i < 4; ++i) gb.setDmgPaletteColor(p, i, pal[i]);

    std::vector<gambatte::uint_least32_t> video(160 * 144, 0), audio(35112 + 2064);
    long frame = 0; unsigned long long sampleClock = 0; size_t shotIdx = 0;
    double sum2 = 0; long cnt = 0; int second = 0; long lcdFrames = 0;
    // audio resampling 2097152 Hz -> 48000 Hz (box filter, good enough for previews/sync)
    unsigned long long inPos = 0, outPos = 0; double accL = 0, accR = 0; long accN = 0;
    std::vector<short> wavOut;
    while (frame < total) {
        pad.state = 0;
        for (auto& e : evs) if (frame >= e.frame && frame < e.frame + 6) pad.state |= e.btn;
        std::size_t samples = 35112;
        std::ptrdiff_t r = gb.runFor(video.data(), 160, audio.data(), samples);
        if (r >= 0) ++lcdFrames;
        const short* pcm = reinterpret_cast<const short*>(audio.data());
        for (size_t i = 0; i < samples; ++i) {
            double l = pcm[2 * i], rr = pcm[2 * i + 1];
            sum2 += (l * l + rr * rr) / 2; ++cnt;
            if (wav) {
                accL += l; accR += rr; ++accN; ++inPos;
                if (inPos * 48000 / 2097152 != outPos) {
                    wavOut.push_back((short)(accL / accN)); wavOut.push_back((short)(accR / accN));
                    accL = accR = 0; accN = 0; ++outPos;
                }
            }
        }
        if (wav && !wavOut.empty()) { fwrite(wavOut.data(), 2, wavOut.size(), wav); wavOut.clear(); }
        sampleClock += samples;
        long newFrame = sampleClock / 35112;
        while (frame < newFrame) {
            ++frame;
            if (raw) {
                for (int p = 0; p < 160 * 144; ++p) {
                    unsigned v = video[p];
                    unsigned char rgb[3] = {(unsigned char)(v >> 16), (unsigned char)(v >> 8), (unsigned char)v};
                    fwrite(rgb, 1, 3, raw);
                }
            }
            if (shotIdx < shots.size() && frame == shots[shotIdx]) {
                char name[64]; snprintf(name, sizeof name, "/f%05ld.png", frame);
                write_png(outdir + name, video.data(), 3); ++shotIdx;
            }
            if (frame % 60 == 0) {
                printf("t=%3ds  audio rms=%6.0f\n", ++second, std::sqrt(sum2 / (cnt ? cnt : 1)));
                sum2 = 0; cnt = 0;
            }
        }
    }
    if (raw) fclose(raw);
    if (writes) fclose(writes);
    if (wav) {
        unsigned bytes = outPos * 4;
        unsigned char h[44] = {'R','I','F','F'}; auto le = [&](int o, unsigned v, int n) { for (int k = 0; k < n; ++k) h[o + k] = (v >> (8 * k)) & 255; };
        le(4, 36 + bytes, 4); memcpy(h + 8, "WAVEfmt ", 8); le(16, 16, 4); le(20, 1, 2); le(22, 2, 2);
        le(24, 48000, 4); le(28, 48000 * 4, 4); le(32, 4, 2); le(34, 16, 2); memcpy(h + 36, "data", 4); le(40, bytes, 4);
        fseek(wav, 0, SEEK_SET); fwrite(h, 1, 44, wav); fclose(wav);
    }
    printf("frames=%ld lcd_frames=%ld\n", frame, lcdFrames);
    return 0;
}
