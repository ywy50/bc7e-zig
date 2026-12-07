// Encode-probe: encode an RGBA8 image with the upstream scalar BC7 encoder,
// for fixtures. Not part of the port.
//
//   bc7enc-encode-probe in.rgba W H out.bin CONFIG [opaque|alpha]
//   bc7enc-encode-probe gen W H out.rgba
//
// The image dimensions must be multiples of four. The block order is
// block-major, row-major inside a block. CONFIG names one parameter set; see
// the list in usage(). The optional word "opaque" forces every texel's alpha
// to 255 before encoding, so the opaque-only mode masks can be exercised on
// an image that also has alpha regions. The optional word "alpha" clamps alpha
// to 254, so the alpha-only mode masks can run over the whole grid instead of
// tripping the opaque-block assertion on the image's opaque blocks.
//
// "gen" writes the committed bright 16x16 source used to exercise the mode 1
// p-bit bias: a deterministic near-white pattern where the 253/255 threshold
// is crossed.

#include "bc7enc.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static void configure(const std::string& name, bc7enc_compress_block_params* p) {
    bc7enc_compress_block_params_init(p);
    bool linear = true;
    if (name == "perceptual") {
        linear = false;
    } else if (name == "linear") {
    } else if (name == "partitions0") {
        p->m_max_partitions = 0;
    } else if (name == "partitions64") {
        p->m_max_partitions = 64;
    } else if (name.size() == 5 && name.compare(0, 4, "uber") == 0) {
        p->m_uber_level = static_cast<uint32_t>(name[4] - '0');
    } else if (name.size() == 6 && name.compare(0, 4, "uber") == 0 && name[5] == 'p') {
        linear = false;
        p->m_uber_level = static_cast<uint32_t>(name[4] - '0');
    } else if (name == "modes1") {
        p->m_mode_mask = 1 << 1;
    } else if (name == "modes1_6") {
        p->m_mode_mask = (1 << 1) | (1 << 6);
    } else if (name == "modes6") {
        p->m_mode_mask = 1 << 6;
    } else if (name == "modes5") {
        p->m_mode_mask = 1 << 5;
    } else if (name == "modes7") {
        p->m_mode_mask = 1 << 7;
    } else if (name == "modes5_7") {
        p->m_mode_mask = (1 << 5) | (1 << 7);
    } else if (name == "modes6_7") {
        p->m_mode_mask = (1 << 6) | (1 << 7);
    } else if (name == "modes5_6_7") {
        p->m_mode_mask = (1 << 5) | (1 << 6) | (1 << 7);
    } else if (name == "modes1_uber1" || name == "modes1_uber2" || name == "modes1_uber4") {
        p->m_mode_mask = 1 << 1;
        p->m_uber_level = static_cast<uint32_t>(name[11] - '0');
    } else if (name == "modes7_uber1" || name == "modes7_uber2" || name == "modes7_uber4") {
        p->m_mode_mask = 1 << 7;
        p->m_uber_level = static_cast<uint32_t>(name[11] - '0');
    } else if (name == "modes5_uber1") {
        p->m_mode_mask = 1 << 5;
        p->m_uber_level = 1;
    } else if (name == "reduced-opaque") {
        p->m_uber_level = 4; // the upstream tool's default quality, clamped to 4
        p->m_mode17_partition_estimation_filterbank = false;
        p->m_mode6_error_weight = .4f;
        p->m_low_frequency_partition_weight = .9999f;
        p->m_quant_mode6_endpoints = true;
        p->m_pbit1_weight = 1.3f;
    } else if (name == "reduced-alpha") {
        p->m_uber_level = 4; // the upstream tool's default quality, clamped to 4
        p->m_mode17_partition_estimation_filterbank = false;
        p->m_mode5_error_weight = .7f;
        p->m_mode6_error_weight = .6f;
        p->m_low_frequency_partition_weight = .9999f;
        p->m_quant_mode6_endpoints = true;
        p->m_pbit1_weight = 1.3f;
    } else if (name == "reduced-perceptual") {
        linear = false;
        p->m_uber_level = 4; // the upstream tool's default quality, clamped to 4
        p->m_mode17_partition_estimation_filterbank = false;
        p->m_mode5_error_weight = .7f;
        p->m_mode6_error_weight = .6f;
        p->m_low_frequency_partition_weight = .9999f;
        p->m_quant_mode6_endpoints = true;
        p->m_pbit1_weight = 1.3f;
    } else if (name == "force-alpha") {
        p->m_force_alpha = true;
    } else if (name == "force-selectors6") {
        p->m_mode_mask = 1 << 6;
        p->m_force_selectors = true;
        for (unsigned i = 0; i < 16; i++) p->m_selectors[i] = static_cast<uint8_t>((i * 7) & 15);
    } else if (name == "bias-pbits") {
        p->m_mode_mask = 1 << 1;
        p->m_bias_mode1_pbits = true;
    } else if (name == "quant6") {
        p->m_mode_mask = 1 << 6;
        p->m_quant_mode6_endpoints = true;
    } else if (name == "nols") {
        p->m_try_least_squares = false;
    } else if (name == "nofilterbank") {
        p->m_mode17_partition_estimation_filterbank = false;
    } else if (name == "weight-mode1") {
        p->m_mode_mask = 1 << 1;
        p->m_mode1_error_weight = 2.0f;
    } else if (name == "weight-mode5") {
        p->m_mode_mask = 1 << 5;
        p->m_mode5_error_weight = 0.5f;
    } else if (name == "weight-mode6") {
        p->m_mode6_error_weight = 0.5f;
    } else if (name == "weight-mode7") {
        p->m_mode_mask = 1 << 7;
        p->m_mode7_error_weight = 0.5f;
    } else if (name == "pbit1-weight") {
        p->m_pbit1_weight = 0.8f;
    } else if (name == "lowfreq-weight") {
        p->m_low_frequency_partition_weight = 0.5f;
    } else if (name == "weights-rgba") {
        p->m_weights[0] = 1;
        p->m_weights[1] = 2;
        p->m_weights[2] = 3;
        p->m_weights[3] = 4;
        linear = false; // the weights are set after the metric would clear them
    } else if (name == "reduced-uber2" || name == "reduced-filterbank-on") {
        // The `-e` set, with one of its members changed: the uber level down to
        // 2, or the filterbank back on as `--scalar-filterbank on` does.
        p->m_uber_level = name == "reduced-uber2" ? 2 : 4;
        p->m_mode17_partition_estimation_filterbank = name == "reduced-filterbank-on";
        p->m_mode6_error_weight = .4f;
        p->m_low_frequency_partition_weight = .9999f;
        p->m_quant_mode6_endpoints = true;
        p->m_pbit1_weight = 1.3f;
    } else if (name == "force-selectors5") {
        // Mode 5's selectors are two bits wide, so a forced value must be 0..3:
        // upstream indexes the mode's own 4-entry palette with it and crashes
        // on anything larger.
        p->m_mode_mask = 1 << 5;
        p->m_force_selectors = true;
        for (unsigned i = 0; i < 16; i++) p->m_selectors[i] = static_cast<uint8_t>(i & 3);
    } else if (name == "bias-pbits-uber2") {
        p->m_mode_mask = 1 << 1;
        p->m_uber_level = 2;
        p->m_bias_mode1_pbits = true;
    } else if (name == "quant6-weight-mode6") {
        p->m_mode_mask = 1 << 6;
        p->m_quant_mode6_endpoints = true;
        p->m_mode6_error_weight = .5f;
    } else if (name == "modes1_6_nols") {
        p->m_mode_mask = (1 << 1) | (1 << 6);
        p->m_try_least_squares = false;
    } else if (name == "force-alpha-modes7") {
        p->m_mode_mask = 1 << 7;
        p->m_force_alpha = true;
    } else {
        std::fprintf(stderr, "bc7enc-encode-probe: unknown config: %s\n", name.c_str());
        std::exit(2);
    }
    if (linear) bc7enc_compress_block_params_init_linear_weights(p);
}

int main(int argc, char** argv) {
    if (argc >= 5 && std::strcmp(argv[1], "gen") == 0) {
        const unsigned width = static_cast<unsigned>(std::strtoul(argv[2], nullptr, 10));
        const unsigned height = static_cast<unsigned>(std::strtoul(argv[3], nullptr, 10));
        std::vector<unsigned char> pixels;
        pixels.reserve(static_cast<size_t>(width) * height * 4);
        for (unsigned y = 0; y < height; y++) {
            for (unsigned x = 0; x < width; x++) {
                pixels.push_back(static_cast<unsigned char>(250 + ((x * 3 + y) % 6)));
                pixels.push_back(static_cast<unsigned char>(248 + ((x + y * 5) % 8)));
                pixels.push_back(static_cast<unsigned char>(252 + ((x * 7 + y * 2) % 4)));
                pixels.push_back(255);
            }
        }
        FILE* out = std::fopen(argv[4], "wb");
        if (!out) {
            std::perror(argv[4]);
            return 1;
        }
        if (std::fwrite(pixels.data(), 1, pixels.size(), out) != pixels.size()) return 1;
        std::fclose(out);
        return 0;
    }

    if (argc < 6) {
        std::fprintf(stderr,
            "usage: bc7enc-encode-probe in.rgba W H out.bin CONFIG [opaque|alpha]\n"
            "       bc7enc-encode-probe gen W H out.rgba\n"
            "CONFIG: linear perceptual partitions0 partitions64 uber0..uber4\n"
            "        uber0p..uber4p modes1 modes1_6 modes6 modes5 modes7 modes5_7\n"
            "        modes6_7 modes5_6_7 modes1_uber{1,2,4} modes5_uber1\n"
            "        modes7_uber{1,2,4} reduced-opaque reduced-alpha\n"
            "        reduced-perceptual force-alpha force-selectors6 bias-pbits\n"
            "        quant6 nols nofilterbank\n");
        return 2;
    }

    const unsigned width = static_cast<unsigned>(std::strtoul(argv[2], nullptr, 10));
    const unsigned height = static_cast<unsigned>(std::strtoul(argv[3], nullptr, 10));
    if (!width || !height || (width & 3) || (height & 3)) {
        std::fprintf(stderr, "dimensions must be non-zero multiples of four\n");
        return 2;
    }

    bool opaque = false;
    bool alpha = false;
    for (int i = 6; i < argc; i++) {
        if (std::strcmp(argv[i], "opaque") == 0)
            opaque = true;
        else if (std::strcmp(argv[i], "alpha") == 0)
            alpha = true;
        else {
            std::fprintf(stderr, "unknown argument: %s\n", argv[i]);
            return 2;
        }
    }

    FILE* f = std::fopen(argv[1], "rb");
    if (!f) {
        std::perror(argv[1]);
        return 1;
    }
    std::vector<unsigned char> pixels(static_cast<size_t>(width) * height * 4);
    if (std::fread(pixels.data(), 1, pixels.size(), f) != pixels.size()) return 1;
    std::fclose(f);

    if (opaque) {
        for (size_t i = 3; i < pixels.size(); i += 4) pixels[i] = 255;
    }
    if (alpha) {
        // Keep the image's alpha variation but make every texel non-opaque, so
        // the alpha-only mode masks can run over the whole block grid.
        for (size_t i = 3; i < pixels.size(); i += 4) {
            if (pixels[i] == 255) pixels[i] = 254;
        }
    }

    bc7enc_compress_block_params params;
    configure(argv[5], &params);

    const unsigned blocks_x = width / 4;
    const unsigned blocks_y = height / 4;
    std::vector<unsigned char> output(static_cast<size_t>(blocks_x) * blocks_y * BC7ENC_BLOCK_SIZE);

    bc7enc_compress_block_init();
    for (unsigned by = 0; by < blocks_y; ++by) {
        for (unsigned bx = 0; bx < blocks_x; ++bx) {
            color_rgba block_pixels[16];
            for (unsigned y = 0; y < 4; ++y) {
                for (unsigned x = 0; x < 4; ++x) {
                    const unsigned char* src = &pixels[((by * 4 + y) * width + bx * 4 + x) * 4];
                    std::memcpy(block_pixels[y * 4 + x].m_c, src, 4);
                }
            }
            unsigned char* dst = &output[(by * blocks_x + bx) * BC7ENC_BLOCK_SIZE];
            bc7enc_compress_block(dst, block_pixels, &params);
        }
    }

    FILE* out = std::fopen(argv[4], "wb");
    if (!out) {
        std::perror(argv[4]);
        return 1;
    }
    if (std::fwrite(output.data(), 1, output.size(), out) != output.size()) return 1;
    std::fclose(out);
    return 0;
}
