// check.py inserts the production graph preflight and mask input branch.
#include <cassert>
#include <cstdlib>
#include <limits>
#include <stdexcept>
#include <string>
#include "clip-model.h"

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

struct Context {
    clip_model model;
};

static void before_graph(Context * ctx, const clip_image_f32 & img) {
    // @PREFLIGHT@
}

// Use a placeholder so checking the limit never allocates pixels or a mask.
static void check_shape(int w, int h, int merge, bool class_token, bool accepted) {
    Context ctx;
    ggml_tensor token{};
    ctx.model.class_embedding = class_token ? &token : nullptr;
    ctx.model.hparams.patch_size = 14;
    ctx.model.hparams.n_merge = merge;
    clip_image_f32 img;
    img.set_size({w * 14, h * 14}, true, false);
    try {
        before_graph(&ctx, img);
        assert(accepted);
    } catch (const std::runtime_error & e) {
        assert(!accepted);
        assert(std::string(e.what()).find("MiniCPM-V 4.6") != std::string::npos);
    }
}

static void check_mask(int pos_w, int pos_h, int merge) {
    clip_hparams hparams;
    hparams.n_merge = merge;
    const int n_pos = pos_w * pos_h;
    int seen = 0;
    auto set_input_i32 = [](const char *, const std::vector<int32_t> &) {};
    auto set_input_f32 = [&](const std::string & name, const std::vector<float> & values) {
        assert(name == "vit_merger_window_mask");
        ++seen;
        const size_t side = static_cast<size_t>(n_pos);
        assert(values.size() == side * side);
        for (size_t row = 0; row < side; ++row) {
            for (size_t col = 0; col < side; ++col) {
                const float expected = row / 4 == col / 4 ? 0.0f : std::numeric_limits<float>::lowest();
                assert(values[row * side + col] == expected);
            }
        }
    };
    // @INPUTS@
    assert(seen == (merge == 4 ? 1 : 0));
}

int main() {
    check_mask(4, 4, 4);
    check_mask(8, 4, 4);
    check_mask(4, 8, 4);
    check_mask(8, 4, 2);
    check_shape(80, 80, 4, false, true);
    check_shape(216, 216, 2, false, true);
    // On the 64-bit CI hosts the signed element count is the tighter bound.
    check_shape(212, 216, 4, false, true);
    check_shape(216, 216, 4, false, false);
    check_shape(0, 4, 4, false, false);
    check_shape(4, 0, 4, false, false);
    check_shape(1024, 4, 4, false, true);
    check_shape(1028, 4, 4, false, false);
    check_shape(4, 1028, 4, false, false);
    check_shape(4, 4, 4, true, false);
}
