// check.py inserts the production guard and both projector input branches.
#include <algorithm>
#include <cassert>
#include <cstdlib>
#include <limits>
#include <map>
#include <numeric>
#include <stdexcept>
#include <string>
#include <utility>
#include "clip-model.h"

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

struct Context {
    clip_model model;
};

static void before_graph(Context * ctx, const clip_image_f32 & img) {
    // @GRID@
}

// Placeholder dimensions are in pixels. No graph or pixel buffer is allocated.
static void check_shape(projector_type type, int w, int h, int merge, bool accepted,
                        int patch = 1, bool class_token = false) {
    Context ctx;
    ggml_tensor token{};
    ctx.model.proj_type = type;
    ctx.model.class_embedding = class_token ? &token : nullptr;
    ctx.model.hparams.patch_size = patch;
    ctx.model.hparams.n_merge = merge;
    clip_image_f32 img;
    img.set_size({w, h}, true, false);
    try {
        before_graph(&ctx, img);
        assert(accepted);
    } catch (const std::runtime_error & e) {
        assert(!accepted);
        assert(std::string(e.what()).find("grid") != std::string::npos);
    }
}

static void check_inputs(projector_type type, int cols, int rows, int merge, int window,
                         bool short_window = false) {
    const int patch_size = 14;
    const int image_size_width = cols * patch_size;
    const int image_size_height = rows * patch_size;
    const int num_patches = cols * rows;
    const int n_pos = num_patches;
    Context context;
    Context * ctx = &context;
    ctx->model.proj_type = type;
    auto & hparams = ctx->model.hparams;
    hparams.patch_size = patch_size;
    hparams.n_merge = merge;
    const bool minimax = type == PROJECTOR_TYPE_MINIMAX_M3;
    const bool enabled = window != 0;
    // The unused selector deliberately disagrees with the active one.
    const bool youtu = type == PROJECTOR_TYPE_YOUTUVL;
    hparams.n_wa_pattern = enabled != youtu ? 1 : 0;
    if (enabled == youtu) {
        hparams.wa_layer_indexes.insert(1);
    }
    // A negative test parameter selects the default 112-pixel window.
    hparams.attn_window_size = window > 0 ? 2 * patch_size * window : 0;
    if (short_window) {
        hparams.attn_window_size = patch_size;
    }
    clip_image_f32 img;
    img.set_size({image_size_width, image_size_height}, true, false);
    before_graph(ctx, img);

    std::map<std::string, std::vector<int32_t>> inputs;
    std::vector<float> mask;
    auto set_input_i32 = [&](const char * name, const std::vector<int32_t> & values) {
        const bool inserted = inputs.emplace(name, values).second;
        assert(inserted);
    };
    auto set_input_f32 = [&](const std::string & name, const std::vector<float> & values) {
        assert(name == "window_mask" && mask.empty());
        mask = values;
    };
    if (minimax) {
        // @MINIMAX@
    } else {
        // @WINDOW@
    }

    // Derive expected tile order by sorting raster IDs, independent of the
    // production loops that walk and fill one partial window at a time.
    const int tile = minimax ? merge : 2;
    const int across = cols / tile;
    const int count = across * (rows / tile);
    const int span = window < 0 ? 4 : window;
    auto group = [&](int id) {
        return std::make_pair(id / across / span, (id % across) / span);
    };
    std::vector<int> order(count);
    std::iota(order.begin(), order.end(), 0);
    if (enabled) {
        std::stable_sort(order.begin(), order.end(), [&](int a, int b) { return group(a) < group(b); });
        assert(inputs.at("inv_window_idx") == order);
        const auto & forward = inputs.at("window_idx");
        assert(forward.size() == order.size());
        for (int i = 0; i < count; ++i) {
            assert(forward[order[i]] == i);
        }
        assert(mask.size() == static_cast<size_t>(num_patches) * num_patches);
        for (int r = 0; r < num_patches; ++r) {
            for (int c = 0; c < num_patches; ++c) {
                const bool same = group(order[r / 4]) == group(order[c / 4]);
                assert(mask[r * num_patches + c] == (same ? 0.0f : std::numeric_limits<float>::lowest()));
            }
        }
    } else {
        assert(mask.empty());
    }
    assert(inputs.size() == (minimax ? 2u : enabled ? 3u : 1u));
    const auto & y = inputs.at(minimax ? "minimax_pos_h" : "positions");
    const auto & x = inputs.at(minimax ? "minimax_pos_w" : "positions");
    const size_t length = minimax ? num_patches : 4 * num_patches;
    assert(x.size() == length && y.size() == length);
    for (int i = 0; i < num_patches; ++i) {
        const int id = order[i / (tile * tile)];
        const int row = id / across * tile + (i / tile) % tile;
        const int col = id % across * tile + i % tile;
        assert(y[i] == row && x[i + (minimax ? 0 : num_patches)] == col);
        if (!minimax) {
            assert(y[i + 2 * num_patches] == row && x[i + 3 * num_patches] == col);
        }
    }
}

int main() {
    const auto mini = PROJECTOR_TYPE_MINIMAX_M3;
    for (int merge : {1, 2, 3, 4}) {
        check_inputs(mini, 5 * merge, 3 * merge, merge, 0);
        check_inputs(mini, merge, 2 * merge, merge, 0);
    }
    for (auto type : {PROJECTOR_TYPE_QWEN25VL, PROJECTOR_TYPE_EXAONE4_5, PROJECTOR_TYPE_YOUTUVL}) {
        for (int window : {0, 1, 2, -1}) {
            check_inputs(type, 10, 6, 2, window);
            check_inputs(type, 6, 10, 2, window);
        }
        // An active window must span at least one full tile.
        try {
            check_inputs(type, 4, 4, 2, 1, true);
            assert(false);
        } catch (const std::runtime_error & e) {
            assert(std::string(e.what()).find("window grid") != std::string::npos);
        }
        check_shape(type, 1026, 4, 2, true);
        check_shape(type, 32768, 16382, 2, true);
        check_shape(type, 32768, 16384, 2, false);
        check_shape(type, 3, 4, 2, false);
        check_shape(type, 4, 3, 2, false);
        check_shape(type, 0, 4, 2, false);
        check_shape(type, 28, 29, 2, false, 14);
        check_shape(type, 56, 84, 2, true, 14);
        check_shape(type, 4, 4, 2, false, 1, true);
    }
    check_shape(mini, 46340, 46340, 2, true);
    check_shape(mini, 46342, 46342, 2, false);
    check_shape(mini, 6, 4, 3, false);
    check_shape(mini, 4, 6, 3, false);
    check_shape(mini, 4, 0, 2, false);
    check_shape(mini, 4, 4, 0, false);
    check_shape(mini, 4, 4, 2, false, 1, true);
    // The new preflight must not apply the 2 by 2 rule to other projectors.
    check_shape(PROJECTOR_TYPE_QWEN2VL, 9, 3, 3, true);
}
