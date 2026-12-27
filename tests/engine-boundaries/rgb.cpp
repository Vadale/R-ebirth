// check.py inserts the RGB admission and upload blocks from clip_encode.
#include <cassert>
#include <cstdlib>
#include <limits>
#include <stdexcept>
#include <string>
#include "clip-model.h"

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }
clip_logger_state g_logger_state = {clip_log_callback_default, nullptr};

static clip_image_f32 image(int width, int height, const std::vector<float> & rgb) {
    clip_image_f32 img;
    img.set_size({width, height}, true, false);
    img.cpy_buf(rgb);
    return img;
}

static std::vector<float> encode(const clip_image_f32_batch & imgs, bool preflight_only = false) {
    // @ADMISSION@
    if (preflight_only) {
        return {};
    }
    std::vector<float> result;
    auto set_input_f32 = [&](const std::string & name, const std::vector<float> & pixels) {
        assert(name == "inp_raw" && result.empty());
        result = pixels;
    };
    // @UPLOAD@
    return result;
}

static void rejected(const clip_image_f32_batch & imgs, const std::string & reason) {
    try {
        encode(imgs, true);
        assert(false && "invalid RGB batch reached graph construction");
    } catch (const std::runtime_error & e) {
        assert(std::string(e.what()).find(reason) != std::string::npos);
    }
}

int main() {
    const auto a = image(2, 1, {1, 2, 3, 4, 5, 6});
    const auto b = image(2, 1, {-1, -2, -3, -4, -5, -6});
    const auto c = image(1, 2, {1, 2, 3, 4, 5, 6});
    const auto grid = image(2, 2, {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12});
    assert(encode({{grid}}) == std::vector<float>({1, 4, 7, 10, 2, 5, 8, 11, 3, 6, 9, 12}));
    assert(encode({{c}}) == std::vector<float>({1, 4, 2, 5, 3, 6}));
    assert(encode({{a, b}}) == std::vector<float>({1, 4, 2, 5, 3, 6, -1, -4, -2, -5, -3, -6}));
    assert(encode({{image(2, 1, {1, 2})}, true}).empty());

    // At the last representable pixel count, only the deliberately short
    // buffer fails. One more pixel must fail the size check first.
    const int last = INT32_MAX / 3;
    rejected({{image(last, 1, {1})}}, "RGB input");
    rejected({{image(last + 1, 1, {1})}}, "RGB dimensions");
    rejected({{image(32768, 32768, {})}}, "RGB dimensions");
    rejected({}, "RGB batch");
    rejected({{image(0, 1, {})}}, "RGB dimensions");
    rejected({{image(1, -1, {})}}, "RGB dimensions");
    rejected({{a, c}}, "RGB input");
    rejected({{a, image(2, 1, {1, 2, 3})}}, "RGB input");
    rejected({{image(1, 1, {1, 2, 3, 4})}}, "RGB input");
}
