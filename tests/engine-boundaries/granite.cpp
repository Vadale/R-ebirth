// check.py inserts the three loader fragments from the bundled clip.cpp.
#include <cassert>
#include <cstdlib>
#include <limits>
#include <stdexcept>
#include <string>

// Check every variadic call against the real vsnprintf wrapper and name macros.
static std::string string_format(const char *, ...) __attribute__((format(printf, 1, 2)));
#include "clip-model.h"

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

static void check_count(size_t n) {
    const std::string key = "feature layers";
    // @BOUND@
}

static void load_hparams(const clip_hparams & hparams) {
    // @MISMATCH@
}

static std::vector<std::string> tensor_names(clip_model & model) {
    const auto & hparams = model.hparams;
    const char * prefix = "v";
    std::vector<std::string> names;
    auto get_tensor = [&](const std::string & name) -> ggml_tensor * {
        names.emplace_back(name.c_str());
        return nullptr;
    };
    // @TENSORS@
    return names;
}

int main() {
    const size_t limit = std::numeric_limits<int>::max();
    check_count(limit);
    try {
        check_count(limit + 1);
        assert(false);
    } catch (const std::runtime_error & e) {
        assert(std::string(e.what()).find("too large") != std::string::npos);
    }

    clip_model model;
    auto & hp = model.hparams;
    hp.feature_layers.resize(11);
    hp.proj_spatial_offsets.resize(2);
    try {
        load_hparams(hp);
        assert(false);
    } catch (const std::runtime_error & e) {
        assert(std::string(e.what()) ==
               "load_hparams: feature_layers.size() 11 != proj_spatial_offsets.size() 2");
    }
    hp.proj_spatial_offsets.resize(11);
    load_hparams(hp);

    // Independent GGUF keys cover the first block and a multi-digit index.
    std::vector<std::string> expected;
    for (int i = 0; i < 11; ++i) {
        const auto base = "v.proj_blk." + std::to_string(i) + ".";
        expected.push_back(base + "img_pos");
        expected.push_back(base + "query");
        for (const char * key : {"linear", "norm", "post_norm",
                 "self_attn_q", "self_attn_k", "self_attn_v", "self_attn_out", "self_attn_norm",
                 "cross_attn_q", "cross_attn_k", "cross_attn_v", "cross_attn_out", "cross_attn_norm",
                 "ffn_up", "ffn_down", "ffn_norm"}) {
            expected.push_back(base + key + ".weight");
            expected.push_back(base + key + ".bias");
        }
    }
    assert(tensor_names(model) == expected);
}
