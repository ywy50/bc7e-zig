// Encode-probe: encode an RGBA8 image with the upstream rgbcx BC4/BC5 HQ
// encoder, for fixtures. Not part of the port.
//
//   bc45-encode-probe bc4|bc5 in.rgba W H out.bin [CHAN0 [CHAN1]]
//                                 [--mode=all|6|8] [--radius=N]
//
// The image dimensions must be multiples of four. BC4 uses CHAN0 and BC5 uses
// CHAN0 and CHAN1, red and green by default. Search radius 5 and both endpoint
// modes are upstream's defaults.

#include "rgbcx.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static bool parse_unsigned(const char* text, unsigned* value) {
    char* end = nullptr;
    const unsigned long parsed = std::strtoul(text, &end, 10);
    if (!text[0] || !end || *end || parsed > 0xFFFFFFFFul) return false;
    *value = static_cast<unsigned>(parsed);
    return true;
}

int main(int argc, char** argv) {
    if (argc < 6) {
        std::fprintf(stderr, "usage: bc45-encode-probe bc4|bc5 in.rgba W H out.bin [CHAN0 [CHAN1]] [--mode=all|6|8] [--radius=N]\n");
        return 2;
    }
    const std::string format = argv[1];
    const unsigned width = static_cast<unsigned>(std::strtoul(argv[3], nullptr, 10));
    const unsigned height = static_cast<unsigned>(std::strtoul(argv[4], nullptr, 10));
    if ((width & 3) || (height & 3)) {
        std::fprintf(stderr, "dimensions must be multiples of four\n");
        return 2;
    }

    unsigned chan0 = 0, chan1 = 1;
    unsigned mode_flags = rgbcx::BC4_USE_ALL_MODES;
    unsigned radius = 5;
    unsigned channel_args = 0;
    for (int i = 6; i < argc; ++i) {
        const char* arg = argv[i];
        if (std::strncmp(arg, "--mode=", 7) == 0) {
            const char* mode = arg + 7;
            if (std::strcmp(mode, "all") == 0) mode_flags = rgbcx::BC4_USE_ALL_MODES;
            else if (std::strcmp(mode, "6") == 0) mode_flags = rgbcx::BC4_USE_MODE6_FLAG;
            else if (std::strcmp(mode, "8") == 0) mode_flags = rgbcx::BC4_USE_MODE8_FLAG;
            else { std::fprintf(stderr, "mode is all, 6 or 8\n"); return 2; }
        } else if (std::strncmp(arg, "--radius=", 9) == 0) {
            if (!parse_unsigned(arg + 9, &radius)) {
                std::fprintf(stderr, "radius is 0..255\n");
                return 2;
            }
        } else if (channel_args == 0) {
            if (!parse_unsigned(arg, &chan0)) { std::fprintf(stderr, "channel is 0..3\n"); return 2; }
            channel_args = 1;
        } else if (channel_args == 1) {
            if (!parse_unsigned(arg, &chan1)) { std::fprintf(stderr, "channel is 0..3\n"); return 2; }
            channel_args = 2;
        } else {
            std::fprintf(stderr, "unexpected argument: %s\n", arg);
            return 2;
        }
    }
    if (chan0 > 3 || chan1 > 3) {
        std::fprintf(stderr, "channels are 0..3\n");
        return 2;
    }

    FILE* f = std::fopen(argv[2], "rb");
    if (!f) { std::perror(argv[2]); return 1; }
    std::vector<unsigned char> pixels(static_cast<size_t>(width) * height * 4);
    if (std::fread(pixels.data(), 1, pixels.size(), f) != pixels.size()) return 1;
    std::fclose(f);

    const unsigned blocks_x = width / 4;
    const unsigned blocks_y = height / 4;
    const unsigned block_size = (format == "bc4") ? 8 : 16;
    std::vector<unsigned char> output(static_cast<size_t>(blocks_x) * blocks_y * block_size);

    rgbcx::init();
    for (unsigned by = 0; by < blocks_y; ++by) {
        for (unsigned bx = 0; bx < blocks_x; ++bx) {
            rgbcx::color32 block_pixels[16];
            for (unsigned y = 0; y < 4; ++y) {
                for (unsigned x = 0; x < 4; ++x) {
                    const unsigned char* src = &pixels[((by * 4 + y) * width + bx * 4 + x) * 4];
                    block_pixels[y * 4 + x].set_noclamp_rgba(src[0], src[1], src[2], src[3]);
                }
            }
            unsigned char* dst = &output[(by * blocks_x + bx) * block_size];
            if (format == "bc4") {
                rgbcx::encode_bc4_hq(dst, block_pixels[0].c + chan0, 4, radius, mode_flags);
            } else if (format == "bc5") {
                rgbcx::encode_bc5_hq(dst, block_pixels[0].c, chan0, chan1, 4, radius, mode_flags);
            } else {
                std::fprintf(stderr, "unknown format: %s\n", format.c_str());
                return 2;
            }
        }
    }

    f = std::fopen(argv[5], "wb");
    if (!f) { std::perror(argv[5]); return 1; }
    if (std::fwrite(output.data(), 1, output.size(), f) != output.size()) return 1;
    std::fclose(f);
    return 0;
}
