// check.py inserts the production graph checks and MiniCPM-V input code.
#include <cassert>
#include <cstdlib>
#include <limits>
#include <map>
#include <stdexcept>
#include <string>
#include "clip-model.h"

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

struct Context {
    clip_model model;
};

static void before_graph(Context * ctx, const clip_image_f32 & img) {
    // @GRID@
    if (ctx->model.proj_type == PROJECTOR_TYPE_MINICPMV4_6) {
        // @PREFLIGHT@
    }
}

// Use a placeholder so checking the limit never allocates pixels or a mask.
static void check_shape(int w, int h, int merge, bool class_token, bool accepted) {
    Context ctx;
    ggml_tensor token{};
    ctx.model.class_embedding = class_token ? &token : nullptr;
    ctx.model.proj_type = merge == 1 ? PROJECTOR_TYPE_MINICPMV : PROJECTOR_TYPE_MINICPMV4_6;
    ctx.model.hparams.patch_size = 14;
    ctx.model.hparams.n_merge = merge;
    clip_image_f32 img;
    img.set_size({w * 14, h * 14}, true, false);
    try {
        before_graph(&ctx, img);
        assert(accepted);
    } catch (const std::runtime_error & e) {
        assert(!accepted);
        const char * prefix = merge == 4 ? "MiniCPM-V 4.6" : "MiniCPM-V";
        assert(std::string(e.what()).find(prefix) != std::string::npos);
    }
}

static void check_inputs(int pos_w, int pos_h, int merge) {
    clip_hparams hparams;
    hparams.n_merge = merge;
    const int num_patches = pos_w * pos_h;
    const int n_pos = num_patches;
    int seen = 0;
    std::map<std::string, std::vector<int32_t>> inputs;
    auto set_input_i32 = [&](const char * name, const std::vector<int32_t> & values) {
        const bool inserted = inputs.emplace(name, values).second;
        assert(inserted);
    };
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
    if (merge == 1) {
        // @LEGACY@
    } else {
        // @INPUTS@
    }
    assert(seen == (merge == 4 ? 1 : 0));
    const auto & buckets = inputs.at("positions");
    assert(buckets.size() == static_cast<size_t>(num_patches));
    for (int i = 0; i < num_patches; ++i) {
        // Exact integer buckets, independently of the floating-point tables.
        const int row = (i / pos_w) * 70 / pos_h;
        const int col = (i % pos_w) * 70 / pos_w;
        assert(buckets[i] == 70 * row + col);
    }

    // Sort the parent raster by parity to recover each child's source indices.
    for (int scale = 1; scale < merge; scale *= 2) {
        const std::string prefix = scale * 2 == merge ? "merger_ds_idx_" : "vit_merger_ds_idx_";
        std::vector<int32_t> expected[4];
        const int width = pos_w / scale;
        for (int i = 0; i < width * (pos_h / scale); ++i) {
            expected[2 * ((i / width) % 2) + (i % width) % 2].push_back(i);
        }
        for (int k = 0; k < 4; ++k) {
            assert(inputs.at(prefix + std::to_string(k)) == expected[k]);
        }
    }
}

int main() {
    for (int merge : {1, 2, 4}) {
        check_inputs(4, 4, merge);
        check_inputs(8, 4, merge);
        check_inputs(4, 8, merge);
        check_inputs(12, 8, merge);
    }
    for (int merge : {1, 2}) {
        check_shape(0, 4, merge, false, false);
        check_shape(4, 0, merge, false, false);
        check_shape(1024, 1024, merge, false, true);
        check_shape(1025, 4, merge, false, false);
        check_shape(4, 1025, merge, false, false);
        check_inputs(1024, 4, merge);
        check_inputs(4, 1024, merge);
    }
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
