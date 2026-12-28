// Linux and macOS Rust CI. Compile the actual decode copy with a count-only
// backend so large shapes never allocate or dereference a large buffer.
#include "llama.h"
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <limits>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }
#define LLAMA_LOG_ERROR(...) ((void) 0)

static size_t transfer(uint32_t n_outputs, uint32_t width, int64_t n_outputs_prev,
                       float * destination, size_t capacity, float * expected) {
    const uint32_t n_outputs_all = n_outputs_prev + n_outputs;
    struct { float * data; size_t size; } embd{destination, capacity};
    struct {
        uint32_t width;
        uint32_t n_embd_out() const { return width; }
    } hparams{width};

    size_t bytes = 0;
    int backend_embd = 1, t_embd = 2;
    auto ggml_backend_tensor_get_async = [&](int backend, int tensor, float * out, size_t offset, size_t count) {
        assert(backend == 1 && tensor == 2 && offset == 0);
        assert(out == expected && bytes == 0);
        bytes = count;
    };
    // @COPY@
    return bytes;
}

static bool fits(int64_t n_outputs_max, uint32_t n_vocab, uint32_t n_embd_out, bool has_embd = true) {
    struct { enum llama_pooling_type pooling_type; } cparams{LLAMA_POOLING_TYPE_NONE};
    // @RESERVE@
    return true;
}

int main() {
    float rows[12] = {};
    assert(transfer(2, 4, 0, rows, 12, rows) == 32);
    assert(transfer(1, 4, 2, rows, 12, rows + 8) == 16);
    assert(transfer(0, 4, 0, rows, 12, rows) == 0);

    // Exactly 2^32 floats, then one additional row. Only the count is observed.
    static_assert(sizeof(size_t) == 8 && sizeof(float) == 4, "64-bit host fixture");
    assert(transfer(65536, 65536, 0, rows, 4294967296ULL, rows) == 17179869184ULL);
    assert(transfer(65537, 65536, 0, rows, 4295032832ULL, rows) == 17180131328ULL);

    // 2^30 rows leave less than 2^32 floats per combined row.
    assert(fits(1073741824, 1, UINT32_MAX - 1));
    assert(!fits(1073741824, 1, UINT32_MAX));
    assert(fits(1073741824, 1, UINT32_MAX, false));
}
