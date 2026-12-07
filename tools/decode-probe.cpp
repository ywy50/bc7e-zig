// Decode-probe: decode blocks with the upstream rgbcx decoders and write RGBA8.
//
//   decode-probe FORMAT VARIANT BLOCKS COUNT OUT
//
// FORMAT is bc1, bc3, bc4 or bc5. VARIANT is ideal, ideal_round4, nvidia or
// amd and only affects BC1/BC3. The output is COUNT * 16 RGBA8 texels. For
// BC4, red carries the value and green/blue are zero; for BC5, red and green
// carry the two channels. This tool exists only to make fixtures for the Zig
// decoder test; it is not part of the port.

#include "rgbcx.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

int main(int argc, char** argv) {
    if (argc != 6) {
        std::fprintf(stderr, "usage: decode-probe FORMAT VARIANT BLOCKS COUNT OUT\n");
        return 2;
    }
    const std::string format = argv[1];
    const std::string variant_name = argv[2];
    const char* in_path = argv[3];
    const unsigned count = static_cast<unsigned>(std::strtoul(argv[4], nullptr, 10));
    const char* out_path = argv[5];

    rgbcx::bc1_approx_mode variant = rgbcx::bc1_approx_mode::cBC1Ideal;
    if (variant_name == "ideal_round4") variant = rgbcx::bc1_approx_mode::cBC1IdealRound4;
    else if (variant_name == "nvidia") variant = rgbcx::bc1_approx_mode::cBC1NVidia;
    else if (variant_name == "amd") variant = rgbcx::bc1_approx_mode::cBC1AMD;

    const unsigned block_size = (format == "bc1" || format == "bc4") ? 8 : 16;
    FILE* f = std::fopen(in_path, "rb");
    if (!f) { std::perror(in_path); return 1; }
    std::vector<unsigned char> input(static_cast<size_t>(count) * block_size);
    if (std::fread(input.data(), 1, input.size(), f) != input.size()) {
        std::fprintf(stderr, "short read: %s\n", in_path);
        return 1;
    }
    std::fclose(f);

    rgbcx::init();
    std::vector<unsigned char> output(static_cast<size_t>(count) * 16 * 4);

    for (unsigned b = 0; b < count; ++b) {
        const unsigned char* block = input.data() + b * block_size;
        rgbcx::color32* pixels = reinterpret_cast<rgbcx::color32*>(output.data() + b * 16 * 4);
        for (unsigned i = 0; i < 16; ++i)
            pixels[i].set_noclamp_rgba(0, 0, 0, 255);

        if (format == "bc1") {
            rgbcx::unpack_bc1(block, pixels, true, variant);
        } else if (format == "bc3") {
            rgbcx::unpack_bc3(block, pixels, variant);
        } else if (format == "bc4") {
            unsigned char values[16];
            rgbcx::unpack_bc4(block, values, 1);
            for (unsigned i = 0; i < 16; ++i) pixels[i].set_noclamp_rgba(values[i], 0, 0, 255);
        } else if (format == "bc5") {
            rgbcx::unpack_bc5(block, pixels, 0, 1, 4);
            for (unsigned i = 0; i < 16; ++i) pixels[i].b = 0, pixels[i].a = 255;
        } else {
            std::fprintf(stderr, "unknown format: %s\n", format.c_str());
            return 2;
        }
    }

    f = std::fopen(out_path, "wb");
    if (!f) { std::perror(out_path); return 1; }
    if (std::fwrite(output.data(), 1, output.size(), f) != output.size()) return 1;
    std::fclose(f);
    return 0;
}
