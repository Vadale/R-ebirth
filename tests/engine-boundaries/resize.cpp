// check.py inserts the production resampler from mtmd-image.cpp.
#include "mtmd-image.h"

#include <algorithm>
#include <cassert>
#include <cmath>
#include <cstdlib>
#include <limits>
#include <stdexcept>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }
clip_logger_state g_logger_state = {clip_log_callback_default, nullptr};

// @RESIZE@

static void rejected(int pixels, double support) {
    try {
        img_tool::make_filter_layout(pixels, support);
        assert(false && "invalid filter dimensions accepted");
    } catch (const std::length_error &) {
    }
}

static void check_layout() {
    // No coefficient storage is allocated in these cases.
    const auto peak = img_tool::make_filter_layout(16380, 2.001);
    assert(peak.ksize == 7 && peak.count == 114660 && peak.offset(16379) == 114653);
    rejected(0, 2);
    rejected(-1, 2);
    rejected(1, std::numeric_limits<double>::quiet_NaN());
    rejected(1, 1073741823.5); // 2 * ceil(support) + 1 exceeds INT32_MAX
    rejected(INT32_MAX, 1073741823); // table exceeds even a 64-bit vector's byte limit
    if (sizeof(size_t) == 8) {
        const auto widest = img_tool::make_filter_layout(1, 1073741823);
        assert(widest.ksize == INT32_MAX && widest.count == INT32_MAX);
        const auto wide = img_tool::make_filter_layout(1073741826, 2);
        assert(wide.ksize == 5 && wide.count == 5368709130ULL);
        assert(wide.bounds_count == 2147483652ULL);
        assert(wide.offset(1073741825) == 5368709125ULL);
    } else {
        rejected(1073741826, 2);
    }
}

static void check_pixels() {
    // Red varies across columns, green down rows. Bilinear interpolation at
    // twice the resolution samples the endpoints and the quarter positions.
    clip_image_u8 src, dst;
    src.set_size({2, 2}, false);
    src.cpy_buf({0, 0, 17, 80, 0, 17, 0, 120, 17, 80, 120, 17});
    const uint8_t red[] = {0, 20, 60, 80};
    const uint8_t green[] = {0, 30, 90, 120};
    for (int w : {2, 4}) {
        for (int h : {2, 4}) {
            img_tool::resize(src, dst, {w, h}, RESIZE_ALGO_BILINEAR, PAD_NONE);
            assert(dst.get_size() == (clip_image_size{w, h}));
            for (int y = 0; y < h; ++y) {
                for (int x = 0; x < w; ++x) {
                    const std::array<uint8_t, 3> expected = {
                        red[w == 2 ? 3*x : x], green[h == 2 ? 3*y : y], 17
                    };
                    assert(dst.get_pixel(x, y) == expected);
                }
            }
        }
    }

    // Downsample a constant field. The odd spare column changes sides
    // between padding modes. Check the exact color of padding separately.
    const std::array<uint8_t, 3> rgb = {13, 53, 97}, pad = {1, 2, 3};
    src.set_size({8, 8}, false);
    img_tool::fill(src, rgb);
    for (auto algo : {RESIZE_ALGO_BILINEAR, RESIZE_ALGO_BICUBIC, RESIZE_ALGO_LANCZOS}) {
        for (auto mode : {PAD_CEIL, PAD_NEAREST}) {
            img_tool::resize(src, dst, {7, 4}, algo, mode, pad);
            const int start = mode == PAD_CEIL ? 1 : 2;
            for (int y = 0; y < 4; ++y) {
                for (int x = 0; x < 7; ++x) {
                    assert(dst.get_pixel(x, y) == (x >= start && x < start + 4 ? rgb : pad));
                }
            }
        }
    }
}

int main() {
    check_layout();
    check_pixels();
}
