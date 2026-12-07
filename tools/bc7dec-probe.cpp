// BC7 decode-probe: decode blocks with the two upstream BC7 decoders.
//
//   bc7dec-probe IMPL BLOCKS OUT
//   bc7dec-probe filter BLOCKS OUT
//
// IMPL is `ref` (vendor/bc7enc_rdo/bc7decomp_ref.cpp) or `fast`
// (vendor/bc7enc_rdo/bc7decomp.cpp). BLOCKS is a whole file of 16-byte BC7
// blocks; OUT receives 16 RGBA8 texels per block, row-major. `filter` writes
// only the blocks the reference decoder accepts, so a generated block set is
// gated on upstream before it becomes a fixture.
//
// On x86-64, bc7decomp.cpp is compiled with its SSE2 path, which is the
// implementation the review asks to be checked against; the scalar fallback it
// replaces computes the same bytes. This tool exists only to make fixtures for
// the Zig decoder test; it is not part of the port.

#include "bc7decomp.h"

#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

static bool decode_one(const std::string& impl, const unsigned char* block, bc7decomp::color_rgba* pixels) {
    if (impl == "ref") return bc7decomp_ref::unpack_bc7(block, pixels);
    return bc7decomp::unpack_bc7(block, pixels);
}

int main(int argc, char** argv) {
    if (argc != 4) {
        std::fprintf(stderr, "usage: bc7dec-probe IMPL|filter BLOCKS OUT\n");
        return 2;
    }
    const std::string impl = argv[1];
    if (impl != "ref" && impl != "fast" && impl != "filter") {
        std::fprintf(stderr, "unknown implementation: %s\n", impl.c_str());
        return 2;
    }

    FILE* f = std::fopen(argv[2], "rb");
    if (!f) { std::perror(argv[2]); return 1; }
    std::vector<unsigned char> input;
    unsigned char chunk[1 << 16];
    size_t got;
    while ((got = std::fread(chunk, 1, sizeof(chunk), f)) != 0) input.insert(input.end(), chunk, chunk + got);
    std::fclose(f);

    if (input.size() % 16 != 0) {
        std::fprintf(stderr, "%s: size %zu is not a whole number of 16-byte blocks\n", argv[2], input.size());
        return 1;
    }
    const size_t count = input.size() / 16;

    std::vector<unsigned char> output;
    output.reserve(count * 16 * 4);
    size_t rejected = 0;
    for (size_t b = 0; b < count; ++b) {
        const unsigned char* block = input.data() + b * 16;
        bc7decomp::color_rgba pixels[16];
        for (unsigned i = 0; i < 16; ++i) pixels[i].set_noclamp_rgba(0, 0, 0, 255);
        const bool ok = (impl == "filter") ? bc7decomp_ref::unpack_bc7(block, pixels)
                                           : decode_one(impl, block, pixels);
        if (!ok) {
            ++rejected;
            if (impl != "filter") {
                std::fprintf(stderr, "%s rejected block %zu (first byte 0x%02x)\n", impl.c_str(), b, block[0]);
                return 1;
            }
            continue;
        }
        if (impl == "filter") {
            output.insert(output.end(), block, block + 16);
        } else {
            const unsigned char* bytes = reinterpret_cast<const unsigned char*>(pixels);
            output.insert(output.end(), bytes, bytes + 16 * 4);
        }
    }

    f = std::fopen(argv[3], "wb");
    if (!f) { std::perror(argv[3]); return 1; }
    if (std::fwrite(output.data(), 1, output.size(), f) != output.size()) return 1;
    std::fclose(f);

    if (impl == "filter") {
        std::fprintf(stderr, "kept %zu of %zu blocks, %zu rejected by the reference decoder\n", count - rejected, count, rejected);
    }
    return 0;
}
