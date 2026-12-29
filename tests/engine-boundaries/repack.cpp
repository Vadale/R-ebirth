// Linux and macOS Rust CI. Compile the actual packers and selection branches.
#include "repack.h"
#include <cassert>
#include <cstdlib>
#include <cstring>
#include <type_traits>
#include <utility>

extern "C" void ggml_abort(const char *, int, const char *, ...) { std::abort(); }

// @PACKERS@

// Model feature decisions without executing architecture-specific instructions.
static const int * select_repack(const ggml_tensor * cur, bool avx, bool dot, bool i8mm,
                                 bool avx512 = false, int sve_bytes = 0) {
    auto ggml_cpu_has_sve = [=] { return sve_bytes != 0; };
    auto ggml_cpu_get_sve_cnt = [=] { return sve_bytes; };
    auto ggml_cpu_has_avx512 = [=] { return avx512; };
    auto ggml_cpu_has_avx2 = [=] { return avx; };
    auto ggml_cpu_has_neon = [=] { return dot || i8mm; };
    auto ggml_cpu_has_dotprod = [=] { return dot; };
    auto ggml_cpu_has_matmul_int8 = [=] { return i8mm; };
    static const int q2_K_8x8_q8_K = 28;
    static const int q5_K_8x8_q8_K = 58, q5_K_8x4_q8_K = 54;
    static const int q6_K_8x8_q8_K = 68, q6_K_8x4_q8_K = 64;
    static const int q4_K_8x8_q8_K = 8, q4_K_8x4_q8_K = 4;
    static const int q8_0_4x8_q8_0 = 8, q8_0_4x4_q8_0 = 4;
    // Encode the format, row group and interleave for the 32-value blocks.
    static const int q4_0_4x4_q8_0 = 144, q4_0_4x8_q8_0 = 148, q4_0_8x8_q8_0 = 188;
    static const int iq4_nl_4x4_q8_0 = 244, iq4_nl_8x8_q8_0 = 288;
    static const int mxfp4_4x4_q8_0 = 344, mxfp4_8x8_q8_0 = 388;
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
static void check_selection(ggml_type type, int tag = 0) {
    auto t = tensor(type, Width, Group);
    assert(!select_repack(&t, false, false, false));
    const bool q2 = type == GGML_TYPE_Q2_K;
    auto avx512 = select_repack(&t, false, false, false, true);
    assert(q2 ? avx512 && *avx512 == tag + 8 : !avx512);
    auto dot = select_repack(&t, false, true, false);
    auto both = select_repack(&t, false, true, true);
    assert(q2 ? !dot : dot && *dot == tag + 4);
    assert(q2 ? !both : both && *both == tag + 8);
    auto avx = select_repack(&t, true, false, false);
    assert(type == GGML_TYPE_Q4_K ? avx && *avx == 8 : !avx);

    // Test only the shape for large tensors. No allocation or weight access.
    static_assert(sizeof(size_t) == 8, "64-bit host fixture");
    auto shape = repack_shape<Block, Width, Group>;
    auto large = tensor(type, 32768LL * Width, 65536);
    assert(shape(&large).bytes == (size_t(1) << 31) * sizeof(Block));
    assert(select_repack(&large, false, !q2, false, q2));
    large = tensor(type, Width, 1LL << 32);
    assert(shape(&large).rows == (1ULL << 32));
    large = tensor(type, (1LL << 32) * Width, Group);
    assert(shape(&large).blocks_per_row == (1ULL << 32));

    t.ne[2] = INT64_MAX;
    assert(!select_repack(&t, false, !q2, false, q2));
    auto limit = tensor(type, Width, (INT64_MAX / Width / Group) * Group);
    assert(shape(&limit).bytes == size_t(limit.ne[1]) * sizeof(Block));
    limit.ne[1] += Group;
    assert(!shape(&limit).bytes);

    for (auto bad : {tensor(type, Width + 8, Group), tensor(type, Width, Group - 1),
                     tensor(type, Width, 0), tensor(type, Width, -Group),
                     tensor(type, 0, Group), tensor(type, INT64_MAX - Width + 1, Group)}) {
        assert(!select_repack(&bad, false, false, false, true));
        assert(!select_repack(&bad, true, false, false));
        assert(!select_repack(&bad, false, true, false));
        assert(!select_repack(&bad, false, false, true));
    }
}

// Read one Q5_K scale/minimum pair from the 12-byte encoding.
static std::pair<int, int> scale_pair(const uint8_t * z, int i) {
    if (i < 4) {
        return {z[i] & 63, z[i+4] & 63};
    }
    return {(z[i-4] >> 6) * 16 + z[i+4] % 16, (z[i] >> 6) * 16 + z[i+4] / 16};
}

template<int Width, class Pack, class Source, class Destination>
static void check_rejected_sizes(ggml_tensor t, int step, Pack pack, Source & src, Destination & dst) {
    static_assert(sizeof(src) == sizeof(dst));
    // Either large dimension would previously narrow to the small tensor.
    memset(dst, 0x55, sizeof(dst));
    auto wide = t;
    wide.ne[0] += (1LL << 32) * Width;
    auto tall = t;
    tall.ne[1] += 1LL << 32;
    assert(pack(&wide, step, src, sizeof(src)) == -1);
    assert(pack(&tall, step, src, sizeof(src)) == -1);
    assert(pack(&t, step, src, sizeof(src) - 1) == -1);
    assert(pack(&t, step, src, sizeof(src) + 1) == -1);
    auto partial = t;
    partial.ne[0] += 8;
    assert(pack(&partial, step, src, sizeof(src)) == -1);
    auto * result = reinterpret_cast<unsigned char *>(&dst);
    for (size_t j = 0; j < sizeof(dst); ++j) {
        assert(result[j] == 0x55);
    }
}

template<class Block, class Packed, class Pack>
static void check_k(ggml_type type, int step, Pack pack) {
    static_assert(sizeof(Packed) == 8 * sizeof(Block));
    constexpr int cols = 3;
    Block src[32 * cols]{};
    Packed dst[4 * cols]{};
    auto * bytes = reinterpret_cast<unsigned char *>(&src);
    for (size_t j = 0; j < sizeof(src); ++j) {
        bytes[j] = (j * 17 + j / sizeof(Block)) % 256;
    }
    auto t = tensor(type, QK_K * cols, 16);
    t.ne[2] = 2;
    t.data = dst;

    check_rejected_sizes<QK_K>(t, step, pack, src, dst);
    assert(pack(&t, step, src, sizeof(src)) == 0);
    for (int row = 0; row < 32; ++row) {
        const int lane = row % 8;
        for (int col = 0; col < cols; ++col) {
            const auto & in = src[row * cols + col];
            const auto & out = dst[(row / 8) * cols + col];
            auto check_field = [lane](const auto & a, const auto & b, size_t chunk) {
                static_assert(sizeof(b) == 8 * sizeof(a));
                for (size_t j = 0; j < sizeof(a); ++j) {
                    assert(b[(j/chunk * 8 + lane) * chunk + j%chunk] == a[j]);
                }
            };
            if constexpr (std::is_same_v<Block, block_q6_K>) {
                assert(out.d[lane] == in.d);
                check_field(in.scales, out.scales, 1);
                check_field(in.ql, out.ql, step);
                check_field(in.qh, out.qh, step);
            } else {
                assert(out.d[lane] == in.GGML_COMMON_AGGR_U.GGML_COMMON_AGGR_S.d);
                assert(out.dmin[lane] == in.GGML_COMMON_AGGR_U.GGML_COMMON_AGGR_S.dmin);
                check_field(in.qs, out.qs, step);
                if constexpr (std::is_same_v<Block, block_q2_K>) {
                    check_field(in.scales, out.scales, 2);
                } else {
                    check_field(in.qh, out.qh, step);
                    for (int i = 0; i < 8; ++i) {
                        assert(scale_pair(in.scales, i) == scale_pair(out.scales + 12*i, lane));
                    }
                }
            }
        }
    }
}

template<class Block, class Packed, int Width, int Group, class Pack>
static void check_4bit(ggml_type type, int step, Pack pack) {
    static_assert(Width == 32 && sizeof(Packed) == Group * sizeof(Block));
    constexpr int cols = 3;
    Block src[4 * Group * cols]{};
    Packed dst[4 * cols]{};
    auto t = tensor(type, Width * cols, 2 * Group);
    t.ne[2] = 2;
    t.data = dst;

    check_rejected_sizes<Width>(t, step, pack, src, dst);
    auto large = tensor(type, Width * 32768LL, 65536);
    auto wide = tensor(type, Width * (1LL << 32), Group);
    auto tall = tensor(type, Width, 1LL << 32);
    auto shape = repack_shape<Block, Width, Group>;
    assert(shape(&large).bytes == (size_t(1) << 31) * sizeof(Block));
    assert(shape(&wide).blocks_per_row == (1ULL << 32));
    assert(shape(&tall).rows == (1ULL << 32));

    // Independent row-to-lane mapping, including Q4_0 sign bits and MXFP4 exponents.
    Packed expected[4 * cols]{};
    for (int row = 0; row < 4 * Group; ++row) {
        for (int col = 0; col < cols; ++col) {
            const int index = row * cols + col;
            const int lane = row % Group;
            auto & in = src[index];
            auto & out = expected[(row / Group) * cols + col];
            if constexpr (std::is_same_v<Block, block_mxfp4>) {
                out.e[lane] = in.e = 1 + index;
            } else {
                out.d[lane] = in.d = 0x3100 + index;
            }
            for (int j = 0; j < Width/2; ++j) {
                in.qs[j] = (17 * index + 29 * j) % 256;
                const int offset = (j/step * Group + lane) * step + j%step;
                out.qs[offset] = in.qs[j] ^ (type == GGML_TYPE_Q4_0 ? 0x88 : 0);
            }
        }
    }
    assert(pack(&t, step, src, sizeof(src)) == 0);
    assert(memcmp(expected, dst, sizeof(dst)) == 0);
}

static void check_4bit_selection(ggml_type type, int tag) {
    const bool q4 = type == GGML_TYPE_Q4_0;
    for (int rows : {4, 8, 12, 16}) {
        auto t = tensor(type, 32, rows);
        auto avx = select_repack(&t, true, false, false);
        assert(rows % 8 == 0 ? avx && *avx == tag + 88 : !avx);
        auto dot = select_repack(&t, false, true, false);
        assert(dot && *dot == tag + 44);
        auto i8mm = select_repack(&t, false, false, true);
        assert(q4 ? i8mm && *i8mm == tag + 48 : !i8mm);
        for (int sve : {0, 32, 64}) {
            auto arm = select_repack(&t, false, true, true, false, sve);
            const int chosen = q4 ? (sve == 32 && rows % 8 == 0 ? 88 : 48) : 44;
            assert(arm && *arm == tag + chosen);
        }
        assert(!select_repack(&t, false, false, false));
    }
    auto large = tensor(type, 32 * 32768LL, 65536);
    assert(select_repack(&large, true, false, false));
    assert(select_repack(&large, false, true, false));
    for (auto bad : {tensor(type, 40, 8), tensor(type, 32, 6), tensor(type, 32, 0),
                     tensor(type, 0, 8), tensor(type, 32, -8), tensor(type, 1LL << 60, 8)}) {
        assert(!select_repack(&bad, true, false, false));
        assert(!select_repack(&bad, false, true, false));
        assert(!select_repack(&bad, false, false, true));
    }
}

int main() {
    for (int step : {4, 8}) {
        check_4bit<block_q4_0, block_q4_0x4, QK4_0, 4>(GGML_TYPE_Q4_0, step, repack_q4_0_to_q4_0_4_bl);
    }
    check_4bit<block_q4_0, block_q4_0x8, QK4_0, 8>(GGML_TYPE_Q4_0, 8, repack_q4_0_to_q4_0_8_bl);
    check_4bit<block_iq4_nl, block_iq4_nlx4, QK4_NL, 4>(GGML_TYPE_IQ4_NL, 4, repack_iq4_nl_to_iq4_nl_4_bl);
    check_4bit<block_iq4_nl, block_iq4_nlx8, QK4_NL, 8>(GGML_TYPE_IQ4_NL, 8, repack_iq4_nl_to_iq4_nl_8_bl);
    check_4bit<block_mxfp4, block_mxfp4x4, QK_MXFP4, 4>(GGML_TYPE_MXFP4, 4, repack_mxfp4_to_mxfp4_4_bl);
    check_4bit<block_mxfp4, block_mxfp4x8, QK_MXFP4, 8>(GGML_TYPE_MXFP4, 8, repack_mxfp4_to_mxfp4_8_bl);
    check_4bit_selection(GGML_TYPE_Q4_0, 100);
    check_4bit_selection(GGML_TYPE_IQ4_NL, 200);
    check_4bit_selection(GGML_TYPE_MXFP4, 300);
    check_k<block_q2_K, block_q2_Kx8>(GGML_TYPE_Q2_K, 8, repack_q2_K_to_q2_K_8_bl);
    for (int step : {4, 8}) {
        check_k<block_q5_K, block_q5_Kx8>(GGML_TYPE_Q5_K, step, repack_q5_K_to_q5_K_8_bl);
        check_k<block_q6_K, block_q6_Kx8>(GGML_TYPE_Q6_K, step, repack_q6_K_to_q6_K_8_bl);
    }
    check_selection<block_q2_K, QK_K, 8>(GGML_TYPE_Q2_K, 20);
    check_selection<block_q5_K, QK_K, 8>(GGML_TYPE_Q5_K, 50);
    check_selection<block_q6_K, QK_K, 8>(GGML_TYPE_Q6_K, 60);
    check_bytes<block_q4_K, block_q4_Kx8, QK_K, 8>(GGML_TYPE_Q4_K, repack_q4_K_to_q4_K_8_bl);
    check_bytes<block_q8_0, block_q8_0x4, QK8_0, 4>(GGML_TYPE_Q8_0, repack_q8_0_to_q8_0_4_bl);
    check_selection<block_q4_K, QK_K, 8>(GGML_TYPE_Q4_K);
    check_selection<block_q8_0, QK8_0, 4>(GGML_TYPE_Q8_0);
}
