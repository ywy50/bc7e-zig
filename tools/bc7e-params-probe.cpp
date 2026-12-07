// Params-probe: encode an RGBA8 image with upstream bc7e at a non-preset
// parameter set, for fixtures. Not part of the port.
//
//   bc7e-params-probe in.rgba W H out.bin CONFIG
//
// Starts from the slowest preset at the linear metric, applies the one change
// named by CONFIG, and calls bc7e_compress_blocks once per image row. Link it
// against the ISPC object tools/build-reference.sh writes, so the bytes are the
// SSE2 exactness target's; tools/make-bc7e-param-fixtures.sh does that.
//
// The pixels must be gathered per block: bc7e wants each block's 16 texels
// consecutive, not the image's linear stream. Passing the linear stream is
// invisible until the baseline is compared with a preset fixture, which the
// script does before writing anything.

#include "bc7e_ispc_bc7enc.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
int main(int argc, char** argv) {
    if (argc != 6) return 2;
    const unsigned width = (unsigned)std::strtoul(argv[2], nullptr, 10);
    const unsigned height = (unsigned)std::strtoul(argv[3], nullptr, 10);
    const std::string config = argv[5];
    FILE* f = std::fopen(argv[1], "rb");
    std::vector<uint32_t> img((size_t)width * height);
    if (std::fread(img.data(), 1, img.size() * 4, f) != img.size() * 4) return 1;
    std::fclose(f);
    const unsigned blocks_x = width / 4, blocks_y = height / 4;
    std::vector<uint64_t> blocks((size_t)blocks_x * blocks_y * 2);
    ispc::bc7e_compress_block_init();
    ispc::bc7e_compress_block_params p;
    std::memset(&p, 0, sizeof(p));
    ispc::bc7e_compress_block_params_init_slowest(&p, false);
    if (config == "baseline") {}
    else if (config == "maxpart8") { p.m_max_partitions_mode[1]=8; p.m_max_partitions_mode[2]=8; p.m_max_partitions_mode[3]=8; p.m_max_partitions_mode[7]=8; }
    else if (config == "uber1mask3") p.m_uber1_mask = 3;
    else if (config == "rotation-masks") { p.m_mode4_rotation_mask = 3; p.m_mode5_rotation_mask = 3; }
    else if (config == "index-mask1") p.m_mode4_index_mask = 1;
    else if (config == "pbit-search") p.m_pbit_search = true;
    else if (config == "refine-2") p.m_refinement_passes = 2;
    else if (config == "opaque-no-mode1") p.m_opaque_settings.m_use_mode[1] = false;
    else if (config == "alpha-no-mode4") p.m_alpha_settings.m_use_mode4 = false;
    else if (config == "alpha-mul2") for (unsigned i=0;i<4;++i) p.m_alpha_settings.m_mode67_error_weight_mul[i] = 2;
    else return 2;
    for (unsigned by = 0; by < blocks_y; ++by) {
        std::vector<uint32_t> chunk((size_t)blocks_x * 16);
        for (unsigned bx = 0; bx < blocks_x; ++bx)
            for (unsigned i = 0; i < 16; ++i) {
                const unsigned x = bx * 4 + (i & 3), y = by * 4 + (i >> 2);
                chunk[(size_t)bx * 16 + i] = img[(size_t)y * width + x];
            }
        ispc::bc7e_compress_blocks(blocks_x, &blocks[(size_t)by * blocks_x * 2], chunk.data(), &p);
    }
    f = std::fopen(argv[4], "wb");
    if (std::fwrite(blocks.data(), 1, blocks.size() * 8, f) != blocks.size() * 8) return 1;
    std::fclose(f);
    return 0;
}
