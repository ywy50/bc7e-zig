// ERT-probe: run the upstream ERT post-processor over a block file, for
// fixtures. Not part of the port.
//
//   ert-probe FORMAT in.rgba W H in.blocks out.blocks
//             LAMBDA LOOKBACK TWO_MATCHES RELATIVE SKIP_ZERO
//             SMOOTH_SCALE MAX_STDDEV RMS_RATIO ULTRASMOOTH ALLOW3 TRANSPARENT
//
// FORMAT is bc1, bc3, bc4, bc5 or bc7. The booleans are 0 or 1. The image
// dimensions must be multiples of four. The block order is block-major,
// row-major inside a block. The per-format call shapes and parameter tweaks
// follow rdo_bc_encoder.cpp's postprocess_rdo(): BC5 runs ERT on red and then
// green, BC3 runs it on the BC4 alpha block and then the BC1 colour block,
// BC4 carries one channel, BC1 uses three and BC7 four. The ultrasmooth MSE
// scales come from a copy of rdo_bc_encoder.cpp's compute_block_mse_scales().

#include <cstdint>

#include "ert.h"
#include "rgbcx.h"
#include "bc7decomp.h"
#include "utils.h"

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

const float ULTRASMOOTH_BLOCK_STD_DEV_THRESHOLD = 2.9f;
const float DARK_THRESHOLD = 13.0f;
const float BRIGHT_THRESHOLD = 222.0f;
const float ULTRAMOOTH_BLOCK_MSE_SCALE = 120.0f;
const uint32_t ULTRASMOOTH_REGION_TOO_SMALL_THRESHOLD = 64;

// Copied from rdo_bc_encoder.cpp. The debug PNG dumps are omitted; the probe
// never passes a debug flag here.
std::vector<float> compute_block_mse_scales(const utils::image_u8& source_image,
    uint32_t blocks_x, uint32_t blocks_y, uint32_t total_blocks) {
    utils::image_u8 ultrasmooth_blocks_vis(blocks_x, blocks_y);

    for (uint32_t by = 0; by < blocks_y; by++) {
        for (uint32_t bx = 0; bx < blocks_x; bx++) {
            utils::color_quad_u8 block_pixels[16];
            source_image.get_block(bx, by, 4, 4, block_pixels);

            utils::tracked_stat y_stats;
            for (uint32_t y = 0; y < 4; y++)
                for (uint32_t x = 0; x < 4; x++)
                    y_stats.update((uint32_t)block_pixels[x + y * 4].get_luma());

            float max_std_dev = utils::compute_block_max_std_dev(block_pixels, 4, 4, 3);
            float yl = utils::clamp(max_std_dev / ULTRASMOOTH_BLOCK_STD_DEV_THRESHOLD, 0.0f, 1.0f);
            yl *= yl;

            float y_avg = y_stats.get_mean();
            if ((y_avg < DARK_THRESHOLD) || (y_avg >= BRIGHT_THRESHOLD))
                yl = 1.0f;

            int k = std::min<int>((int)(yl * 255.0f + .5f), 255);
            ultrasmooth_blocks_vis.fill_box(bx, by, 1, 1, utils::color_quad_u8((uint8_t)k, 255));
        }
    }

    {
        utils::image_u8 next_vis(ultrasmooth_blocks_vis);
        for (int y = 0; y < (int)blocks_y; y++) {
            for (int x = 0; x < (int)blocks_x; x++) {
                int m = 0;
                for (int dy = -1; dy <= 1; dy++)
                    for (int dx = -1; dx <= 1; dx++)
                        if (ultrasmooth_blocks_vis.get_clamped(x + dx, y + dy).r == 255)
                            m = std::max<int>(m, ultrasmooth_blocks_vis.get_clamped(x + dx, y + dy).r);
                next_vis(x, y).set((uint8_t)m, 255);
            }
        }
        ultrasmooth_blocks_vis.swap(next_vis);
    }

    for (uint32_t pass = 0; pass < 32; pass++) {
        utils::image_u8 next_vis(ultrasmooth_blocks_vis);
        for (int y = 0; y < (int)blocks_y; y++) {
            for (int x = 0; x < (int)blocks_x; x++) {
                if (ultrasmooth_blocks_vis.get_clamped(x, y).r < 255) {
                    int m = 0;
                    for (int dy = -1; dy <= 1; dy++)
                        for (int dx = -1; dx <= 1; dx++)
                            if (ultrasmooth_blocks_vis.get_clamped(x + dx, y + dy).r == 255)
                                m++;
                    if (m >= 5)
                        next_vis.set_pixel_clipped(x, y, utils::color_quad_u8(255, 255, 255, 255));
                }
            }
        }
        ultrasmooth_blocks_vis.swap(next_vis);
    }

    utils::image_u8 orig_ultrasmooth_blocks_vis(ultrasmooth_blocks_vis);

    for (uint32_t by = 0; by < blocks_y; by++) {
        for (uint32_t bx = 0; bx < blocks_x; bx++) {
            if (ultrasmooth_blocks_vis(bx, by).r != 0)
                continue;

            std::vector<utils::image_u8::pixel_coord> filled_pixels;
            filled_pixels.reserve(256);

            uint32_t total_set_pixels = ultrasmooth_blocks_vis.flood_fill(bx, by,
                utils::color_quad_u8(255, 255, 255, 255), utils::color_quad_u8(0, 0, 0, 255),
                &filled_pixels);

            if (total_set_pixels < ULTRASMOOTH_REGION_TOO_SMALL_THRESHOLD) {
                for (uint32_t i = 0; i < filled_pixels.size(); i++)
                    orig_ultrasmooth_blocks_vis(filled_pixels[i].m_x, filled_pixels[i].m_y) =
                        utils::color_quad_u8(255, 255, 255, 255);
            }
        }
    }

    ultrasmooth_blocks_vis = orig_ultrasmooth_blocks_vis;

    std::vector<float> block_mse_scales(total_blocks);
    for (uint32_t by = 0; by < blocks_y; by++)
        for (uint32_t bx = 0; bx < blocks_x; bx++)
            block_mse_scales[bx + by * blocks_x] =
                (ultrasmooth_blocks_vis(bx, by).r == 0) ? ULTRAMOOTH_BLOCK_MSE_SCALE : -1.0f;
    return block_mse_scales;
}

struct unpack_state {
    bool allow_3color = false;
    bool transparent_black = true;
    rgbcx::bc1_approx_mode approx = rgbcx::bc1_approx_mode::cBC1Ideal;
};

bool unpack_bc1_block(const void* pBlock, ert::color_rgba* pPixels, uint32_t block_index, void* pUser_data) {
    (void)block_index;
    const unpack_state* state = (const unpack_state*)pUser_data;
    const bool used_3color_mode = rgbcx::unpack_bc1(pBlock, pPixels, true, state->approx);
    if (used_3color_mode) {
        if (!state->allow_3color)
            return false;
        if (!state->transparent_black) {
            const rgbcx::bc1_block* block = (const rgbcx::bc1_block*)pBlock;
            for (uint32_t y = 0; y < 4; y++)
                for (uint32_t x = 0; x < 4; x++)
                    if (block->get_selector(x, y) == 3)
                        return false;
        }
    }
    return true;
}

bool unpack_bc4_block(const void* pBlock, ert::color_rgba* pPixels, uint32_t block_index, void* pUser_data) {
    (void)block_index;
    (void)pUser_data;
    std::memset(pPixels, 0, sizeof(ert::color_rgba) * 16);
    rgbcx::unpack_bc4(pBlock, (uint8_t*)pPixels, 4);
    return true;
}

bool unpack_bc7_block(const void* pBlock, ert::color_rgba* pPixels, uint32_t block_index, void* pUser_data) {
    (void)block_index;
    (void)pUser_data;
    return bc7decomp::unpack_bc7(pBlock, (bc7decomp::color_rgba*)pPixels);
}

float lerp(float a, float b, float s) { return a + (b - a) * s; }

} // namespace

int main(int argc, char** argv) {
    if (argc != 18 && argc != 19) {
        std::fprintf(stderr,
            "usage: ert-probe FORMAT in.rgba W H in.blocks out.blocks\n"
            "       LAMBDA LOOKBACK TWO_MATCHES RELATIVE SKIP_ZERO SMOOTH_SCALE\n"
            "       MAX_STDDEV RMS_RATIO ULTRASMOOTH ALLOW3 TRANSPARENT [APPROX]\n"
            "APPROX is 0 ideal, 1 ideal_round4, 2 nvidia, 3 amd (default 0).\n");
        return 2;
    }
    const std::string format = argv[1];
    const unsigned width = (unsigned)std::strtoul(argv[3], nullptr, 10);
    const unsigned height = (unsigned)std::strtoul(argv[4], nullptr, 10);
    if ((width & 3) || (height & 3)) {
        std::fprintf(stderr, "dimensions must be multiples of four\n");
        return 2;
    }

    const bool is_bc1 = (format == "bc1");
    const bool is_bc3 = (format == "bc3");
    const bool is_bc4 = (format == "bc4");
    const bool is_bc5 = (format == "bc5");
    const bool is_bc7 = (format == "bc7");
    if (!is_bc1 && !is_bc3 && !is_bc4 && !is_bc5 && !is_bc7) {
        std::fprintf(stderr, "unknown format: %s\n", format.c_str());
        return 2;
    }

    ert::reduce_entropy_params params;
    params.m_lambda = (float)std::atof(argv[7]);
    params.m_lookback_window_size = (uint32_t)std::strtoul(argv[8], nullptr, 10);
    params.m_try_two_matches = std::strtoul(argv[9], nullptr, 10) != 0;
    params.m_allow_relative_movement = std::strtoul(argv[10], nullptr, 10) != 0;
    params.m_skip_zero_mse_blocks = std::strtoul(argv[11], nullptr, 10) != 0;
    params.m_smooth_block_max_mse_scale = (float)std::atof(argv[12]);
    params.m_max_smooth_block_std_dev = (float)std::atof(argv[13]);
    params.m_max_allowed_rms_increase_ratio = (float)std::atof(argv[14]);
    const bool ultrasmooth = std::strtoul(argv[15], nullptr, 10) != 0;
    const bool allow_3color = std::strtoul(argv[16], nullptr, 10) != 0;
    const bool transparent_black = std::strtoul(argv[17], nullptr, 10) != 0;

    FILE* f = std::fopen(argv[2], "rb");
    if (!f) { std::perror(argv[2]); return 1; }
    std::vector<unsigned char> pixels((size_t)width * height * 4);
    if (std::fread(pixels.data(), 1, pixels.size(), f) != pixels.size()) return 1;
    std::fclose(f);

    const unsigned blocks_x = width / 4;
    const unsigned blocks_y = height / 4;
    const uint32_t total_blocks = blocks_x * blocks_y;
    const unsigned block_size = (is_bc1 || is_bc4) ? 8 : 16;

    f = std::fopen(argv[5], "rb");
    if (!f) { std::perror(argv[5]); return 1; }
    std::vector<unsigned char> blocks((size_t)total_blocks * block_size);
    if (std::fread(blocks.data(), 1, blocks.size(), f) != blocks.size()) return 1;
    std::fclose(f);

    std::vector<utils::color_quad_u8> block_pixels((size_t)total_blocks * 16);
    for (unsigned by = 0; by < blocks_y; by++)
        for (unsigned bx = 0; bx < blocks_x; bx++)
            for (unsigned y = 0; y < 4; y++)
                for (unsigned x = 0; x < 4; x++) {
                    const unsigned char* src = &pixels[((by * 4 + y) * width + bx * 4 + x) * 4];
                    block_pixels[(bx + by * blocks_x) * 16 + x + y * 4].set(src[0], src[1], src[2], src[3]);
                }

    utils::image_u8 source_image(width, height);
    for (unsigned y = 0; y < height; y++)
        for (unsigned x = 0; x < width; x++) {
            const unsigned char* src = &pixels[(y * width + x) * 4];
            source_image(x, y).set(src[0], src[1], src[2], src[3]);
        }
    std::vector<float> mse_scales = compute_block_mse_scales(source_image, blocks_x, blocks_y, total_blocks);

    unpack_state state;
    state.allow_3color = allow_3color;
    state.transparent_black = transparent_black;
    if (argc == 19) {
        switch (std::strtoul(argv[18], nullptr, 10)) {
        case 0: state.approx = rgbcx::bc1_approx_mode::cBC1Ideal; break;
        case 1: state.approx = rgbcx::bc1_approx_mode::cBC1IdealRound4; break;
        case 2: state.approx = rgbcx::bc1_approx_mode::cBC1NVidia; break;
        case 3: state.approx = rgbcx::bc1_approx_mode::cBC1AMD; break;
        default: std::fprintf(stderr, "unknown approximation\n"); return 2;
        }
    }
    rgbcx::init(state.approx);

    uint32_t total_modified = 0;
    bool ok = true;

    if (is_bc7) {
        params.m_lookback_window_size = std::max(16U, params.m_lookback_window_size);
        for (uint32_t i = 0; i < total_blocks; i++)
            if (mse_scales[i] > 0.0f)
                mse_scales[i] = std::max(params.m_smooth_block_max_mse_scale,
                    mse_scales[i] * std::min(params.m_lambda, 3.0f));
        ok = ert::reduce_entropy(blocks.data(), total_blocks, 16, 16, 4, 4, 4,
            (const ert::color_rgba*)block_pixels.data(), params, total_modified,
            unpack_bc7_block, &state, ultrasmooth ? &mse_scales : nullptr);
    } else if (is_bc5) {
        params.m_lookback_window_size = std::max(16U, params.m_lookback_window_size);
        std::vector<utils::color_quad_u8> red((size_t)total_blocks * 16), green((size_t)total_blocks * 16);
        for (uint32_t i = 0; i < total_blocks * 16; i++) {
            red[i].set(block_pixels[i].r, 0, 0, 0);
            green[i].set(block_pixels[i].g, 0, 0, 0);
        }
        params.m_color_weights[1] = 0;
        params.m_color_weights[2] = 0;
        params.m_color_weights[3] = 0;
        uint32_t modified_r = 0, modified_g = 0;
        ok = ert::reduce_entropy(blocks.data(), total_blocks, 16, 8, 4, 4, 1,
            (const ert::color_rgba*)red.data(), params, modified_r, unpack_bc4_block, &state);
        if (ok)
            ok = ert::reduce_entropy(blocks.data() + 8, total_blocks, 16, 8, 4, 4, 1,
                (const ert::color_rgba*)green.data(), params, modified_g, unpack_bc4_block, &state);
        total_modified = modified_r + modified_g;
    } else if (is_bc4) {
        params.m_color_weights[1] = 0;
        params.m_color_weights[2] = 0;
        params.m_color_weights[3] = 0;
        ok = ert::reduce_entropy(blocks.data(), total_blocks, 8, 8, 4, 4, 1,
            (const ert::color_rgba*)block_pixels.data(), params, total_modified,
            unpack_bc4_block, &state);
    } else if (is_bc1) {
        params.m_color_weights[3] = 0;
        for (uint32_t i = 0; i < total_blocks; i++)
            if (mse_scales[i] > 0.0f)
                mse_scales[i] = std::max(params.m_smooth_block_max_mse_scale,
                    mse_scales[i] * std::min(params.m_lambda, 3.0f));
        ok = ert::reduce_entropy(blocks.data(), total_blocks, 8, 8, 4, 4, 3,
            (const ert::color_rgba*)block_pixels.data(), params, total_modified,
            unpack_bc1_block, &state, ultrasmooth ? &mse_scales : nullptr);
    } else {
        params.m_lookback_window_size = std::max(16U, params.m_lookback_window_size);
        std::vector<utils::color_quad_u8> alpha((size_t)total_blocks * 16);
        for (uint32_t i = 0; i < total_blocks * 16; i++)
            alpha[i].set(block_pixels[i].a, 0, 0, 0);

        params.m_color_weights[3] = 0;
        ert::reduce_entropy_params alpha_params(params);
        alpha_params.m_color_weights[1] = 0;
        alpha_params.m_color_weights[2] = 0;
        alpha_params.m_color_weights[3] = 0;

        for (uint32_t i = 0; i < total_blocks; i++)
            if (mse_scales[i] > 0.0f)
                mse_scales[i] = std::max(params.m_smooth_block_max_mse_scale,
                    mse_scales[i] * std::min(params.m_lambda, 3.0f));

        state.allow_3color = false;
        state.transparent_black = false;

        uint32_t modified_alpha = 0, modified_rgb = 0;
        ok = ert::reduce_entropy(blocks.data(), total_blocks, 16, 8, 4, 4, 1,
            (const ert::color_rgba*)alpha.data(), alpha_params, modified_alpha,
            unpack_bc4_block, &state);
        if (ok)
            ok = ert::reduce_entropy(blocks.data() + 8, total_blocks, 16, 8, 4, 4, 3,
                (const ert::color_rgba*)block_pixels.data(), params, modified_rgb,
                unpack_bc1_block, &state, ultrasmooth ? &mse_scales : nullptr);
        total_modified = modified_alpha + modified_rgb;
    }

    if (!ok) {
        std::fprintf(stderr, "ert-probe: reduce_entropy failed\n");
        return 1;
    }

    f = std::fopen(argv[6], "wb");
    if (!f) { std::perror(argv[6]); return 1; }
    if (std::fwrite(blocks.data(), 1, blocks.size(), f) != blocks.size()) return 1;
    std::fclose(f);
    std::printf("modified %u/%u\n", total_modified, total_blocks);
    return 0;
}
