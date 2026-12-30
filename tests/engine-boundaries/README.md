# Engine boundary regressions

D-059 retains llama.cpp b10828 and backports three bounded corrections. The
public API, JSON limits, floating-point arithmetic, model weights and frozen goldens
are unchanged. These controls need no model download.

| Mechanism | Reachability and correction | Evidence and limits |
|---|---|---|
| Grammar candidates | A model vocabulary token can encode a legal 2048-scalar JSON string using 24576 escape code points. Schema depth and token-count limits do not bound native recursion per code point. Replace candidate recursion with upstream iteration. | Source-derived native regression on a 2 MiB stack; actual `CompiledSchema` and native candidate filter in Rust tests. No malformed model loading or model-quality claim. |
| M-RoPE positions | Ordinary image preprocessing aligns dimensions to patch size times merge factor. GLM/Qwen metadata can configure the merge factor, while old loops always emit 2 x 2 positions. Use whole tiles and the actual factor. Paddle retains fixed factor 2 and gains the upstream alignment assertion. | 48 aligned coordinate cases plus 2 window remappings under ASan/UBSan. Factor 1 original source overflows. This is not acceptance of arbitrary projector models or malformed metadata generally. |
| Metal indices | Separate embedding and trace contexts can exceed 32767 tokens; source truncates the MoE token index to signed 16 bits. Matrix output offsets also used signed 32-bit products. Widen those six expressions as upstream. | 8 source-derived scalar arithmetic cases include 32767/32768 and large offsets, without huge allocations. The C++ host check is not an actual Metal kernel run; platform execution remains a separate limitation. |

Upstream corrections: [grammar PR 31153](https://github.com/ggml-org/llama.cpp/pull/31153),
[M-RoPE PR 31336](https://github.com/ggml-org/llama.cpp/pull/31336),
[Metal PR 30072](https://github.com/ggml-org/llama.cpp/pull/30072). The grammar
backport excludes unrelated parser-depth/common/server changes. No performance
claim is inferred from the upstream results.

## Granite 4 Vision formatting (D-064)

The same Linux and macOS check compiles the loader's count guard, metadata
comparison and tensor loop with the bundled formatter, model types and name
macros. A test-only printf attribute makes argument count and type errors
fatal at compile time. The test checks the existing integer limit without a
large allocation, distinct sizes in the diagnostic and all 34 names for each
of 11 blocks against independently specified keys. It records lookup names
in place of fetching weights. Model loading is outside this test.

## MiniCPM-V 4.6 window mask (D-066)

The same Linux and macOS jobs extract the check before graph construction
and the complete 4.6 input branch. Placeholder images exercise admission on
both sides of the signed element limit without allocating pixels or masks.
They also cover empty grids, the per-axis bucket capacity and a class token
that would disagree with the graph's patch count. Small rectangular and
square grids check every float against independent four-token membership.
Merge factor 2 must bypass the dense mask and its size limit. These tests
exercise native code without loading projector weights or running a GPU.

## MiniCPM-V position grids (D-075)

Linux and macOS Rust CI also exercise the mask-free paths. In this
fixture, 1 selects the legacy projector and 2 or 4 selects the 4.6 merge
factor. Placeholder images check each empty or oversized axis and the
1024 by 1024 limit without constructing a graph. The original factor 4
mask checks remain active. Small square and rectangular grids and narrow
strips at the axis limit exercise both position loops. Integer division
gives independent expected buckets. Grouping the parent raster by row
and column parity checks all four index vectors at each reduction.

## Projector index grids (D-076)

Linux and macOS Rust CI compile the pre-graph check and both input branches
from `clip.cpp`. Placeholder dimensions cover empty and incomplete tiles,
class tokens, signed graph limits and a width above 1024 patches. MiniMax
M3 uses merge factors 1 through 4. The three window-capable projectors
exercise both selector conventions, disabled and default windows, partial
edge windows and a window too small for one tile.

The fixture uses a stable sort of raster tile IDs to check both maps. It
also verifies every coordinate plane and mask entry against tile membership.
Only small grids allocate inputs. No model or GPU is required.

## Vision patch merge layout (D-077)

Linux and macOS Rust CI compile the merge helper from `clip.cpp` under
ASan and UBSan. The fixture records tensor shapes without allocating
their data. It checks both permutations, intermediate channel counts,
rectangular grids, padding and merge factors 2, 3 and 4. Inconsistent
inputs and dimensions beyond the signed stride range must be rejected
before the first reshape. The fixture checks graph construction only.

## Fused vision QKV views (D-078)

Linux and macOS Rust CI compile the split from `clip.cpp` under ASan
and UBSan. The fixture records all three view calls and checks their
order, offsets and strides across heads, positions and batches. Cover
padded rows, both signed offset boundaries and inconsistent layouts
without allocating large tensors. Invalid layouts must fail before the
first view. The fixture does not execute a model or attention kernels.

## RGB image staging (D-067)

The Linux and macOS jobs compile the batch checks and pixel copy from
`clip_encode` with the bundled image types. Hand-written expected planes
cover row order, channels and two consecutive images. A separate case
checks that audio bypasses both RGB blocks. Small buffers and placeholders
exercise the signed size boundary without a large allocation. Rejection
cases also cover empty batches, invalid axes, swapped dimensions with equal
pixel counts, and short or long backing buffers. They stop before graph
construction. The fixture captures the upload without running a model.

## Token embedding copy (D-068)

The Linux and macOS jobs compile the unpooled decode copy and the
output reservation check from `llama-context.cpp`. A recording backend
checks a second batch's destination, the byte counts at and above
2^32 floats and the empty case. The reservation check covers both
sides of the combined logits and embedding byte limit and a logits-only
call. The fixture uses 12 floats on a 64-bit host. It does not allocate
the large buffers, load weights or execute a GPU kernel.

## Encoder embedding copies (D-074)

Linux and macOS compile the encoder output checks and copies from
`llama-context.cpp`. A recording backend checks the tensor, destination,
offset, order and exact byte count for token embeddings and optional
NextN hidden states, separately and together. Cases cover the 32-bit
element boundary, the host byte limit, disabled outputs and mean pooling.
A short buffer on either output must fail before any copy. Large cases
use counts only, without allocating the simulated buffers or loading a model.

## KV value indices (D-069)

Linux and macOS compile the V index builder and writer from
`llama-kv-cache.cpp`, the slot layout and the graph error handler.
A recording allocator checks counts at and above 2^32 indices and
both sides of the I64 storage limit on 64-bit hosts. Rejected sizes
must stop graph construction before tensor creation. Small, reordered
streams check every index in both layouts, including a valid call
after failure. The fixture never allocates the large tensors or loads
weights.

## CPU weight repacking (D-070)

The Linux and macOS jobs compile the eight-row Q4_K and four-row Q8_0
packers, their block converters and the corresponding selection branches.
The fixture simulates CPU features and checks both interleave widths
against bytes laid out independently from source coordinates. It exercises
multiple groups and planes, a wrong byte count, incomplete blocks, invalid
groups, wide counts and the signed element limit. Large cases use shape
metadata only. These tests do not execute architecture-specific matrix
multiplication kernels.

## Resize filter tables (D-071)

The Linux and macOS jobs compile the image resampler from `mtmd-image.cpp`.
They check kernel width, coefficient counts and final offsets past the
32-bit boundary without allocating those tables. A two-color-axis pattern
checks horizontal, vertical and combined interpolation against known pixel
values. A constant field checks downsampling with bilinear, bicubic and
Lanczos filters and both placements of an odd padding column. These cases
exercise the native resampler without decoding a file or loading a model.

## Eight-row K quantizations (D-072)

The same CPU fixture exercises Q2_K with an eight-byte interleave and
Q5_K and Q6_K with four and eight bytes. It checks every field, including
Q5_K scales and minima decoded independently from the packed bytes.
Oversized dimensions that would truncate to a small tensor must fail
without changing the output buffer. The fixture simulates AVX-512 and
Arm feature selection and never allocates the large tensors.

## Q4_0, IQ4_NL and MXFP4 repacking (D-073)

Check the seven supported combinations of row group and interleave on
multi-plane tensors with distinct data for every block. The independent
byte layout includes Q4_0 sign conversion, IQ4_NL scales and MXFP4
exponents. Test oversized dimensions with small buffers and require
rejection without a write. Simulate AVX2, NEON and SVE decisions,
including the Q4_0 four-row fallback when eight rows do not fit.
These checks do not run architecture-specific multiplication kernels.

## Commands and CI routes

`python3 tests/engine-boundaries/check.py --evidence <new-directory>` compiles
source-derived units with Clang ASan/UBSan. Source hashes, commands, outputs and
exit codes are retained. Linux Rust CI and the existing native Mac host job run
this control; failure cannot become a skipped success.

`cargo test --locked -p rebirth-llm` includes the real compiled-schema candidate
regression, alongside existing numerical/security/resource coverage. macOS R CI
compiles the Metal backend; shader compilation is not GPU execution evidence.

The founder authorized these corrections for the unsubmitted 0.6.2 candidate.
The previously prepared archive remains immutable; final preparation must use a
separate production archive checked from the complete accepted source. Passing
checks authorize the requested merge, not CRAN upload or a tag/release.
