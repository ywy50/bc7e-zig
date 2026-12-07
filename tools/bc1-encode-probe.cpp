// Encode-probe: encode an RGBA8 image with the upstream rgbcx BC1/BC3
// encoder, for fixtures. Not part of the port.
//
//   bc1-encode-probe bc1 in.rgba W H out.bin LEVEL ALLOW3 TRANSPARENT
//   bc1-encode-probe bc3hq in.rgba W H out.bin LEVEL [RADIUS [MODES]]
//   bc1-encode-probe bc3 in.rgba W H out.bin LEVEL
//
// The image dimensions must be multiples of four. The block order is
// block-major, row-major inside a block, which is the order the Zig encoder
// sees. ALLOW3 and TRANSPARENT are 0 or 1. bc3hq defaults to
// alpha_search_rad = BC4_DEFAULT_SEARCH_RAD and alpha_modes =
// BC4_USE_ALL_MODES.

#include "rgbcx.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

int main(int argc, char** argv) {
    if (argc < 6) {
        std::fprintf(stderr,
            "usage: bc1-encode-probe bc1 in.rgba W H out.bin LEVEL ALLOW3 TRANSPARENT\n"
            "       bc1-encode-probe bc3hq in.rgba W H out.bin LEVEL\n");
        return 2;
    }
    const std::string format = argv[1];
    const unsigned width = static_cast<unsigned>(std::strtoul(argv[3], nullptr, 10));
    const unsigned height = static_cast<unsigned>(std::strtoul(argv[4], nullptr, 10));
    if ((width & 3) || (height & 3)) {
        std::fprintf(stderr, "dimensions must be multiples of four\n");
        return 2;
    }
    const unsigned level = static_cast<unsigned>(std::strtoul(argv[6], nullptr, 10));
    uint32_t alpha_radius = rgbcx::BC4_DEFAULT_SEARCH_RAD;
    uint32_t alpha_modes = rgbcx::BC4_USE_ALL_MODES;

    bool allow_3color = false, transparent_black = false;
    const bool is_bc1 = (format == "bc1");
    if (is_bc1) {
        if (argc != 9) {
            std::fprintf(stderr, "bc1 needs LEVEL ALLOW3 TRANSPARENT\n");
            return 2;
        }
        allow_3color = std::strtoul(argv[7], nullptr, 10) != 0;
        transparent_black = std::strtoul(argv[8], nullptr, 10) != 0;
    } else if (format == "bc3") {
    } else if (format == "bc3hq") {
        if (argc >= 8) alpha_radius = static_cast<uint32_t>(std::strtoul(argv[7], nullptr, 10));
        if (argc >= 9) alpha_modes = static_cast<uint32_t>(std::strtoul(argv[8], nullptr, 10));
    } else {
        std::fprintf(stderr, "unknown format: %s\n", format.c_str());
        return 2;
    }

    FILE* f = std::fopen(argv[2], "rb");
    if (!f) { std::perror(argv[2]); return 1; }
    std::vector<unsigned char> pixels(static_cast<size_t>(width) * height * 4);
    if (std::fread(pixels.data(), 1, pixels.size(), f) != pixels.size()) return 1;
    std::fclose(f);

    const unsigned blocks_x = width / 4;
    const unsigned blocks_y = height / 4;
    const unsigned block_size = is_bc1 ? 8 : 16;
    std::vector<unsigned char> output(static_cast<size_t>(blocks_x) * blocks_y * block_size);

    rgbcx::init(rgbcx::bc1_approx_mode::cBC1Ideal);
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
            if (is_bc1)
                rgbcx::encode_bc1(level, dst, block_pixels[0].c, allow_3color, transparent_black);
            else if (format == "bc3")
                rgbcx::encode_bc3(level, dst, block_pixels[0].c);
            else
                rgbcx::encode_bc3_hq(level, dst, block_pixels[0].c, alpha_radius, alpha_modes);
        }
    }

    f = std::fopen(argv[5], "wb");
    if (!f) { std::perror(argv[5]); return 1; }
    if (std::fwrite(output.data(), 1, output.size(), f) != output.size()) return 1;
    std::fclose(f);
    return 0;
}
