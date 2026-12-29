// Linux and macOS Rust CI. Compile the actual packers and selection branches.
#include "repack.h"
#include <cassert>
#include <cstdlib>
#include <cstring>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

// @PACKERS@

// Model feature decisions without executing architecture-specific instructions.
static const int * select_repack(const ggml_tensor * cur, bool avx, bool dot, bool i8mm) {
    auto ggml_cpu_has_avx2 = [=] { return avx; };
    auto ggml_cpu_has_neon = [=] { return dot || i8mm; };
    auto ggml_cpu_has_dotprod = [=] { return dot; };
    auto ggml_cpu_has_matmul_int8 = [=] { return i8mm; };
    static const int q4_K_8x8_q8_K = 8, q4_K_8x4_q8_K = 4;
    static const int q8_0_4x8_q8_0 = 8, q8_0_4x4_q8_0 = 4;
    // @SELECT@
    return nullptr;
}

static ggml_tensor tensor(ggml_type type, int64_t cols, int64_t rows) {
    ggml_tensor t{};
    t.type = type;
    t.ne[0] = cols;
    t.ne[1] = rows;
    t.ne[2] = t.ne[3] = 1;
    return t;
}

template<class Block, class Packed, int Width, int Group, class Pack>
static void check_bytes(ggml_type type, Pack pack) {
    // Two groups in each of two planes. Give every row and column distinct data.
    constexpr int cols = 3;
    Block src[4 * Group * cols]{};
    Packed dst[4 * cols]{};
    auto t = tensor(type, Width * cols, 2 * Group);
    t.ne[2] = 2;
    t.data = dst;
    for (size_t i = 0; i < sizeof(src)/sizeof(Block); ++i) {
        for (size_t j = 0; j < sizeof(src[i].qs); ++j) {
            src[i].qs[j] = int((17*i + j) % 127);
        }
    }
    memset(dst, 0x55, sizeof(dst));
    assert(pack(&t, 4, src, sizeof(src) - 1) == -1);
    for (auto byte : dst[0].qs) {
        assert(byte == 0x55);
    }
    for (int step : {4, 8}) {
        // Construct the expected output from source coordinates. Scale fields are zero.
        Packed expected[4 * cols]{};
        for (int row = 0; row < 4 * Group; ++row) {
            for (int col = 0; col < cols; ++col) {
                auto & out = expected[(row / Group) * cols + col];
                const auto & in = src[row * cols + col];
                for (size_t j = 0; j < sizeof(in.qs); ++j) {
                    out.qs[(j/step * Group + row%Group) * step + j%step] = in.qs[j];
                }
            }
        }
        memset(dst, 0x55, sizeof(dst));
        assert(pack(&t, step, src, sizeof(src)) == 0);
        assert(memcmp(expected, dst, sizeof(dst)) == 0);
    }
}

template<class Block, int Width, int Group>
static void check_selection(ggml_type type) {
    auto t = tensor(type, Width, Group);
    assert(!select_repack(&t, false, false, false));
    assert(*select_repack(&t, false, true, false) == 4);
    assert(*select_repack(&t, false, true, true) == 8);
    auto avx = select_repack(&t, true, false, false);
    assert(type == GGML_TYPE_Q4_K ? avx && *avx == 8 : !avx);

    // Test only the shape for large tensors. No allocation or weight access.
    static_assert(sizeof(size_t) == 8, "64-bit host fixture");
    auto shape = repack_shape<Block, Width, Group>;
    auto large = tensor(type, 32768LL * Width, 65536);
    assert(shape(&large).bytes == (size_t(1) << 31) * sizeof(Block));
    assert(select_repack(&large, false, true, false));
    large = tensor(type, Width, 1LL << 32);
    assert(shape(&large).rows == (1ULL << 32));
    large = tensor(type, (1LL << 32) * Width, Group);
    assert(shape(&large).blocks_per_row == (1ULL << 32));

    t.ne[2] = INT64_MAX;
    assert(!select_repack(&t, false, true, false));
    auto limit = tensor(type, Width, (INT64_MAX / Width / Group) * Group);
    assert(shape(&limit).bytes == size_t(limit.ne[1]) * sizeof(Block));
    limit.ne[1] += Group;
    assert(!shape(&limit).bytes);

    for (auto bad : {tensor(type, Width + 8, Group), tensor(type, Width, Group - 1),
                     tensor(type, Width, 0), tensor(type, Width, -Group),
                     tensor(type, 0, Group), tensor(type, INT64_MAX - Width + 1, Group)}) {
        assert(!select_repack(&bad, true, false, false));
        assert(!select_repack(&bad, false, true, false));
        assert(!select_repack(&bad, false, false, true));
    }
}

int main() {
    check_bytes<block_q4_K, block_q4_Kx8, QK_K, 8>(GGML_TYPE_Q4_K, repack_q4_K_to_q4_K_8_bl);
    check_bytes<block_q8_0, block_q8_0x4, QK8_0, 4>(GGML_TYPE_Q8_0, repack_q8_0_to_q8_0_4_bl);
    check_selection<block_q4_K, QK_K, 8>(GGML_TYPE_Q4_K);
    check_selection<block_q8_0, QK8_0, 4>(GGML_TYPE_Q8_0);
}
