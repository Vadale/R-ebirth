// Linux and macOS Rust CI. Record the production graph's shapes without
// allocating data, including at the signed ggml_permute stride boundary.
#include "clip-impl.h"
#include <array>
#include <cassert>
#include <cstdlib>
#include <limits>
#include <stdexcept>
#include <vector>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

struct clip_graph {
    ggml_context * ctx0 = nullptr;
    clip_image_f32 img;
    const int patch_size = 1;
    ggml_tensor * build_patch_merge_permute(ggml_tensor *, int);
    void cb(ggml_tensor *, const char *, int) {}
};

// @MERGE@

static bool reject;
using Shape = std::array<int64_t, 3>;
static std::vector<Shape> shapes;

int64_t ggml_nelements(const ggml_tensor * t) {
    return t->ne[0] * t->ne[1] * t->ne[2] * t->ne[3];
}

size_t ggml_row_size(ggml_type type, int64_t n) {
    assert(type == GGML_TYPE_F32);
    return sizeof(float) * n;
}

ggml_tensor * ggml_reshape_3d(ggml_context *, ggml_tensor * t, int64_t c, int64_t w, int64_t h) {
    assert(!reject && "invalid merge must stop before the first reshape");
    assert(ggml_nelements(t) == c * w * h);
    shapes.push_back({c, w, h});
    t->ne[0] = c;
    t->ne[1] = w;
    t->ne[2] = h;
    return t;
}

ggml_tensor * ggml_pad(ggml_context *, ggml_tensor * t, int c, int w, int h, int b) {
    assert(c == 0 && b == 0 && w >= 0 && h >= 0);
    t->ne[1] += w;
    t->ne[2] += h;
    return t;
}

ggml_tensor * ggml_permute(ggml_context *, ggml_tensor * t, int a, int b, int c, int d) {
    assert(a == 0 && b == 2 && c == 1 && d == 3);
    std::swap(t->ne[1], t->ne[2]);
    return t;
}

ggml_tensor * ggml_cont_3d(ggml_context * ctx, ggml_tensor * t, int64_t c, int64_t w, int64_t h) {
    return ggml_reshape_3d(ctx, t, c, w, h);
}

ggml_tensor * ggml_cont_2d(ggml_context * ctx, ggml_tensor * t, int64_t c, int64_t n) {
    return ggml_reshape_3d(ctx, t, c, n, 1);
}

static void check(int w, int h, int64_t channels, int factor,
                  int tiles_x = 0, int tiles_y = 0, int64_t merged = 0, int extra = 0) {
    clip_graph graph;
    graph.img.set_size({w, h}, true, false);
    ggml_tensor input{};
    input.type = GGML_TYPE_F32;
    input.ne[0] = channels;
    input.ne[1] = int64_t(w) * h + extra;
    input.ne[2] = input.ne[3] = 1;
    reject = merged == 0;
    shapes.clear();
    try {
        auto * out = graph.build_patch_merge_permute(&input, factor);
        assert(!reject && out->ne[0] == merged && out->ne[1] == int64_t(tiles_x) * tiles_y);
        const std::vector<Shape> expected = {
            {channels, w, h},
            {channels * factor, tiles_x, int64_t(tiles_y) * factor},
            {merged, tiles_y, tiles_x},
            {merged, int64_t(tiles_x) * tiles_y, 1},
        };
        assert(shapes == expected);
    } catch (const std::runtime_error &) {
        assert(reject && shapes.empty());
    }
}

int main() {
    check(8, 6, 3, 2, 4, 3, 12);
    check(5, 7, 3, 2, 3, 4, 12);
    check(7, 5, 2, 3, 3, 2, 18);
    check(1, 1, 8, 4, 1, 1, 128);

    // Invalid layouts must stop before any graph operation.
    check(5, 7, 3, 2, 0, 0, 0, 1);  // source length disagrees with the grid
    check(0, 4, 3, 2);
    check(4, 0, 3, 2);
    check(4, 4, 0, 2);
    check(4, 4, 3, 1);
    check(2, 2, int64_t(INT32_MAX) + 1, 2);
    check(2, 2, 1073741824, 2);  // first unshuffle width
    check(2, 2, 536870912, 2);   // second unshuffle width
    check(INT32_MAX, 1, 1, 2);

    // A single patch pads to four. Check both sides of the byte stride limit.
    check(1, 1, 134217727, 2, 1, 1, 536870908);
    check(1, 1, 134217728, 2);
}
