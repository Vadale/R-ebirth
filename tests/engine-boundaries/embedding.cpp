// Linux and macOS Rust CI. Compile the encoder and decoder copies with a count-only
// backend so large shapes never allocate or dereference a large buffer.
#include "llama.h"
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <limits>
#include <vector>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }
#define LLAMA_LOG_ERROR(...) ((void) 0)

// Compile the encoder's output selection and transfers together. The backend
// records the request without touching the simulated large buffers.
struct ggml_backend {};

static void check_encoder(uint32_t n_tokens, uint32_t width, size_t capacity, size_t next_capacity,
                          size_t expected_bytes, int expected_status = 0,
                          enum llama_pooling_type pooling = LLAMA_POOLING_TYPE_NONE) {
    float rows[2] = {};
    struct { float * data; size_t size; } embd{capacity ? rows : nullptr, capacity},
                                          embd_nextn{rows + 1, next_capacity}, logits{};
    struct {
        uint32_t width;
        uint32_t n_embd_out() const { return width; }
        uint32_t n_cls_out = 1;
    } hparams{width};
    struct { bool embeddings_nextn; enum llama_pooling_type pooling_type; } cparams{next_capacity != 0, pooling};
    struct {
        ggml_tensor hidden{};
        ggml_tensor * get_h_nextn() { return &hidden; }
    } result;
    auto * res = &result;
    ggml_tensor token{};
    auto * t_embd = &token;
    ggml_tensor * t_logits = nullptr;
    const int64_t n_vocab = 1;
    struct { uint32_t n_seqs_unq; int seq_id_unq[1], seq_idx[1]; } ubatch{};
    const bool pooled = pooling != LLAMA_POOLING_TYPE_NONE;
    ubatch.n_seqs_unq = pooled ? 1 : 0;
    std::vector<std::vector<float>> embd_seq(1);
    struct { int get() const { return 0; } } sched;
    ggml_backend backend;
    auto ggml_backend_sched_get_tensor_backend = [&](int, ggml_tensor *) { return &backend; };

    unsigned calls = 0;
    auto ggml_backend_tensor_get_async = [&](ggml_backend_t b, ggml_tensor * tensor, float * out,
                                             size_t offset, size_t bytes) {
        assert(expected_status == 0 && b == &backend && offset == 0);
        const bool first = capacity && calls == 0;
        assert(tensor == (first ? &token : &result.hidden));
        assert(out == (pooled ? embd_seq[0].data() : first ? rows : rows + 1));
        assert(bytes == expected_bytes);
        ++calls;
    };
    auto extract = [&]() {
        // @ENCODER@
        return 0;
    };
    assert(extract() == expected_status);
    const unsigned outputs = unsigned(capacity != 0) + unsigned(!pooled && next_capacity != 0);
    assert(calls == (expected_bytes ? outputs : 0));
}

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

    // Each active output uses the same full count and its own float capacity.
    check_encoder(2, 4, 8, 12, 32);
    check_encoder(2, 4, 0, 0, 0);
    check_encoder(2, 4, 0, 8, 0, 0, LLAMA_POOLING_TYPE_MEAN);
    check_encoder(2, 4, 4, 4, 16, 0, LLAMA_POOLING_TYPE_MEAN);
    check_encoder(65536, 65536, 4294967296ULL, 0, 17179869184ULL);
    check_encoder(65537, 65536, 0, 4295032832ULL, 17180131328ULL);
    check_encoder(65537, 65536, 4295032832ULL, 4295032832ULL, 17180131328ULL);

    // Reject either short buffer before the first copy.
    check_encoder(65536, 65536, 4294967295ULL, 4294967296ULL, 0, -2);
    check_encoder(65536, 65536, 4294967296ULL, 4294967295ULL, 0, -2);
    // (2^31 - 1) * (2^31 + 1) is the last representable float count.
    check_encoder(2147483647, 2147483649U, SIZE_MAX, 0, SIZE_MAX - 3);
    check_encoder(2147483647, 2147483650U, 0, SIZE_MAX, 0, -2);

    // 2^30 rows leave less than 2^32 floats per combined row.
    assert(fits(1073741824, 1, UINT32_MAX - 1));
    assert(!fits(1073741824, 1, UINT32_MAX));
    assert(fits(1073741824, 1, UINT32_MAX, false));
}
