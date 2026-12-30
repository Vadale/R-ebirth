// Linux and macOS Rust CI. Record the three production ggml_view_4d calls
// without allocating the projected matrix at the signed offset boundaries.
#include "ggml.h"
#include <cassert>
#include <limits>
#include <stdexcept>

static ggml_tensor views[3];
static int calls;
static bool reject;

int64_t ggml_blck_size(ggml_type type) {
    assert(type == GGML_TYPE_F32);
    return 1;
}

size_t ggml_type_size(ggml_type type) {
    assert(type == GGML_TYPE_F32);
    return sizeof(float);
}

size_t ggml_row_size(ggml_type type, int64_t n) {
    return ggml_type_size(type) * n;
}

ggml_tensor * ggml_view_4d(ggml_context *, ggml_tensor * src, int64_t d, int64_t h,
                            int64_t p, int64_t b, size_t nh, size_t np, size_t nb, size_t offset) {
    assert(!reject && "invalid QKV must stop before the first view");
    assert(calls < 3);
    auto & v = views[calls++];
    v.view_src = src;
    v.view_offs = offset;
    v.ne[0] = d;
    v.ne[1] = h;
    v.ne[2] = p;
    v.ne[3] = b;
    v.nb[1] = nh;
    v.nb[2] = np;
    v.nb[3] = nb;
    return &v;
}

static void split(int d_head, int n_head, int64_t n_pos, int64_t B, int64_t cols, int64_t rows,
                  size_t pitch, size_t span) {
    ggml_context * ctx0 = nullptr;
    ggml_tensor projected{};
    projected.type = GGML_TYPE_F32;
    projected.ne[0] = cols;
    projected.ne[1] = rows;
    projected.ne[2] = projected.ne[3] = 1;
    projected.nb[0] = sizeof(float);
    projected.nb[1] = pitch;
    auto * cur = &projected;
    ggml_tensor * Qcur = nullptr, * Kcur = nullptr, * Vcur = nullptr;
    calls = 0;
    reject = span == 0;
    try {
        // @QKV@
    } catch (const std::runtime_error &) {
        assert(reject && calls == 0);
        return;
    }
    assert(!reject && calls == 3);
    assert(Qcur == &views[0] && Kcur == &views[1] && Vcur == &views[2]);
    for (int i = 0; i < 3; ++i) {
        const auto & v = views[i];
        assert(v.view_src == cur && v.view_offs == i * span);
        assert(v.ne[0] == d_head && v.ne[1] == n_head && v.ne[2] == n_pos && v.ne[3] == B);
        assert(v.nb[1] == sizeof(float) * d_head && v.nb[2] == pitch && v.nb[3] == pitch * n_pos);
    }
}

int main() {
    split(1, 1, 1, 1, 3, 1, 12, 4);
    split(4, 3, 5, 2, 36, 10, 144, 48);
    split(5, 2, 3, 4, 31, 12, 128, 40); // trailing column and row padding

    split(4, 3, 5, 2, 35, 10, 144, 0); // too few columns despite sufficient pitch
    split(4, 3, 5, 2, 36, 10, 143, 0);
    split(4, 3, 5, 2, 36, 9, 144, 0);
    split(0, 3, 5, 2, 36, 10, 144, 0);
    split(4, -1, 5, 2, 36, 10, 144, 0);
    split(4, 3, 0, 2, 36, 10, 144, 0);
    split(4, 3, 5, 0, 36, 10, 144, 0);
    const size_t limit = std::numeric_limits<size_t>::max();
    split(1, 1, 2, 1, 3, 2, limit / 2 + 1, 0);
    split(1, 1, 1, 2, 3, 2, limit / 2 + 1, 0);
    split(1, 1, 1, 2, 3, 2, limit / 2, 4);

    // V alone, then K and V, cross INT_MAX in elements. Offsets are bytes.
    split(32768, 32768, 1, 1, 3221225472LL, 1, 12ULL << 30, 4ULL << 30);
    split(65536, 32768, 1, 1, 6442450944LL, 1, 24ULL << 30, 8ULL << 30);
}
