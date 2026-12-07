// Wrapper-probe: encode an RGBA8 image with upstream rgbcx entry points whose
// Zig wrappers lack an independent oracle. Not part of the port.
//
//   wrapper-probe MODE in.rgba W H out.bin
//
// MODE is one of:
//   bc1force  encode_bc1(level 18, three-colour + transparent black, forced
//             selectors (i*5+1)&3: a BC1 selector is 2 bits)
//   bc1solid  encode_bc1_solid_block from each block's first texel, three-colour
//             allowed
//   bc3flags  encode_bc3(flags = two least-squares passes | likely total
//             orderings, total orderings 8)
//   bc4force  encode_bc4_hq(radius 5, all modes, forced selectors (i*3+2)&7)
//   bc5basic  encode_bc5(red, green)
//
// Dimensions must be multiples of four. Block order and texel order match the
// Zig encoder's input.

#include "rgbcx.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static const uint32_t kTwoLeastSquaresPasses = 4;
static const uint32_t kUseLikelyTotalOrderings = 2;

int main(int argc, char** argv) {
    if (argc != 6) {
        std::fprintf(stderr, "usage: wrapper-probe MODE in.rgba W H out.bin\n");
        return 2;
    }
    const std::string mode = argv[1];
    const unsigned width = static_cast<unsigned>(std::strtoul(argv[3], nullptr, 10));
    const unsigned height = static_cast<unsigned>(std::strtoul(argv[4], nullptr, 10));
    if ((width & 3) || (height & 3)) {
        std::fprintf(stderr, "dimensions must be multiples of four\n");
        return 2;
    }

    FILE* f = std::fopen(argv[2], "rb");
    if (!f) { std::perror(argv[2]); return 1; }
    std::vector<unsigned char> pixels(static_cast<size_t>(width) * height * 4);
    if (std::fread(pixels.data(), 1, pixels.size(), f) != pixels.size()) return 1;
    std::fclose(f);

    unsigned char sels[16];
    for (unsigned i = 0; i < 16; ++i)
        sels[i] = static_cast<unsigned char>((mode == "bc4force") ? ((i * 3 + 2) & 7) : ((i * 5 + 1) & 3));

    const unsigned blocks_x = width / 4;
    const unsigned blocks_y = height / 4;
    const unsigned block_size = (mode == "bc1force" || mode == "bc1solid" || mode == "bc4force") ? 8 : 16;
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
            if (mode == "bc1force") {
                rgbcx::encode_bc1(18, dst, block_pixels[0].c, true, true, sels);
            } else if (mode == "bc1solid") {
                const rgbcx::color32& c = block_pixels[0];
                rgbcx::encode_bc1_solid_block(dst, c.r, c.g, c.b, true);
            } else if (mode == "bc3flags") {
                rgbcx::encode_bc3(dst, block_pixels[0].c, kTwoLeastSquaresPasses | kUseLikelyTotalOrderings, 8);
            } else if (mode == "bc4force") {
                rgbcx::encode_bc4_hq(dst, block_pixels[0].c, 4, 5, rgbcx::BC4_USE_ALL_MODES, sels);
            } else if (mode == "bc5basic") {
                rgbcx::encode_bc5(dst, block_pixels[0].c, 0, 1, 4);
            } else {
                std::fprintf(stderr, "unknown mode: %s\n", mode.c_str());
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
