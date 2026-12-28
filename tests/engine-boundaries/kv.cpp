// Linux and macOS Rust CI. Record tensor shapes without allocating their data.
// check.py inserts the production V index builder, writer and graph boundary.
#include "ggml-backend.h"
#include <cassert>
#include <cstdint>
#include <cstdlib>
#include <limits>
#include <memory>
#include <stdexcept>
#include <vector>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }
#define LLAMA_LOG_ERROR(...) ((void) 0)

static ggml_tensor recorded;
static bool allocated, marked;

ggml_tensor * ggml_new_tensor_1d(ggml_context *, ggml_type type, int64_t count) {
    assert(!allocated && type == GGML_TYPE_I64);
    allocated = true;
    recorded.ne[0] = count;
    return &recorded;
}

void ggml_set_input(ggml_tensor * t) {
    assert(t == &recorded && allocated);
    marked = true;
}

bool ggml_backend_buffer_is_host(ggml_backend_buffer_t) { return true; }

using llama_seq_id = int32_t;
struct llama_ubatch { uint32_t n_tokens; };
struct llama_kv_cache {
    // @SLOTS@
    bool v_trans;
    struct {
        uint32_t width;
        uint32_t n_embd_v_gqa_max() const { return width; }
    } hparams;
    uint32_t get_size() const { return 4; }
    ggml_tensor * build_input_v_idxs(ggml_context *, const llama_ubatch &) const;
    void set_input_v_idxs(ggml_tensor *, const llama_ubatch *, const slot_info &) const;
};

// @BUILD@
// @WRITE@

struct llm_graph_context { ggml_tensor * input; };

static ggml_tensor * build(const llama_kv_cache & cache, const llama_ubatch & params) {
    allocated = marked = false;
    auto build_arch_graph = [&](const llama_ubatch & batch) {
        auto graph = std::make_unique<llm_graph_context>();
        graph->input = cache.build_input_v_idxs(nullptr, batch);
        return graph;
    };
    // @GRAPH@
    return llm->input;
}

static void check_indices(bool transposed, const std::vector<int64_t> & expected) {
    const llama_kv_cache cache{transposed, {3}};
    const llama_ubatch batch{4};
    const llama_kv_cache::slot_info slots{0, 1, {1, 0}, {{3, 1}, {0, 2}}};
    auto * t = build(cache, batch);
    assert(t && marked && t->ne[0] == int64_t(expected.size()));
    std::vector<int64_t> data(expected.size(), -1);
    t->data = data.data();
    cache.set_input_v_idxs(t, &batch, slots);
    assert(data == expected);
    t->data = nullptr;
}

int main() {
    check_indices(false, {7, 5, 0, 2});
    check_indices(true, {15, 19, 23, 13, 17, 21, 0, 4, 8, 2, 6, 10});

    // Only the transposed layout expands each token into a row of indices.
    assert(build({false, {65536}}, {65536})->ne[0] == 65536);
    assert(build({true, {65536}}, {65536})->ne[0] == 4294967296LL);
    assert(build({true, {65536}}, {65537})->ne[0] == 4295032832LL);

    // Check both sides of the I64 storage limit without reserving any bytes.
    static_assert(sizeof(size_t) == 8, "64-bit host fixture");
    assert(build({true, {2147483647}}, {1073741824})->ne[0] == 2305843008139952128LL);
    assert(build({true, {2147483648U}}, {1073741824}) == nullptr);
    assert(!allocated && !marked);
    assert(build({true, {UINT32_MAX}}, {UINT32_MAX}) == nullptr);
    assert(!allocated && !marked);
    check_indices(true, {15, 19, 23, 13, 17, 21, 0, 4, 8, 2, 6, 10});
}
