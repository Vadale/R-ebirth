# vendor/ — provenance records only

Per **DECISIONS.md D-006** the build-consumed llama.cpp snapshot lives *inside the
package* at `rebirth/src/llama.cpp/` (self-containment for `R CMD build`/`R CMD
check` and CRAN — D-005). This top-level `vendor/` directory is **not a build
input**; it is a provenance record that mirrors the pin so the canonical
tag + digest live next to the repo-root `NOTICE`. The authoritative record (with
the full prune manifest and reproduction steps) is
`rebirth/src/llama.cpp/VENDORING.md`.

## Pinned llama.cpp

| Field | Value |
|---|---|
| Upstream | https://github.com/ggml-org/llama.cpp |
| Tag | `b10828` (released 2026-09-06) |
| License | MIT (reproduced in the repo-root `NOTICE`) |
| Release tarball SHA256 | `da0a960b36505081df726d35552ae71e84c5b7da313d41d9c52055f0d85b0247` |
| Pruned tree SHA256 (pre-patch) | `e89c0d0b00b6d31cccf55ff5463a06455617341c15b966d5daeda89fb03b27b5` |
| Pruned tree SHA256 (post-patch) | `f992e5e016a05b3807fb20fa3486d406cffba4629b397422031dd8c31b2a0136` |

The snapshot includes the multimodal library sources (`tools/mtmd/` +
`vendor/stb/stb_image.h` + `vendor/miniaudio/miniaudio.h` + `vendor/hash/`),
updated for native Spark 2.5 support (D-032). Native third-party license records
are in the repo-root `NOTICE`.

The same pinned tag feeds the WP6a harness B "unpatched reference" build
(ARCHITECTURE.md §11), so the pin recorded here and in `VENDORING.md` is the
single canonical record both the package build and the reference build consume.

## Patches

The rebirth patch set lives with the source it patches, at
`rebirth/src/llama.cpp/patches/` (committed applied, D-015): `0001` (WP5
ablation hook, D-012/D-016). Patch `0002` (WP-V1 library-only mtmd build)
is retired because b10828 provides that build path upstream. The pre-patch SHA above is the pristine pruned upstream tree; the
post-patch SHA is the committed tree (CI gate G4).

D-050 restores the unchanged b10828 CUDA source directory for the optional Linux
backend. The version and existing patches are unchanged; both tree digests above
include the restored files. This also corrects the obsolete post-patch mirror.

D-058 adds the direct `<cerrno>` include for the existing GGUF error diagnostic
as patch 0007. Upstream b10828 and the pre-patch tree are unchanged; the
post-patch identity above matches the build-consumed VENDORING.md.

## D-059: bounded engine safety backports

The b10828 pin, upstream archive and pre-patch digest are unchanged. Patch0008
backports only candidate-filter iteration from [PR31153](https://github.com/ggml-org/llama.cpp/pull/31153),
whole merge tiles from [PR31336](https://github.com/ggml-org/llama.cpp/pull/31336),
and wider Metal indices from [PR30072](https://github.com/ggml-org/llama.cpp/pull/30072).
No common/server changes or parser-depth policy are imported. API, schema bounds,
model weights, floating-point computations, taps and independent goldens remain
unchanged. See `tests/engine-boundaries/README.md` for reachability and test limits.


## D-061: direct standard-header dependencies

Patch0009 adds `<cstdlib>` to `src/llama-graph.h`, `src/llama-mmap.cpp` and
`src/llama-vocab.cpp`, with standard-qualified environment, allocation and
integer-conversion calls. libc++23 no longer supplies these declarations through
incidental includes. POSIX allocation keeps its existing global declaration.
The engine pin, upstream archive, pre-patch tree, debug semantics, allocation,
taps and numerical operations are unchanged. See
`tests/cran/README-engine-headers.md` for actual-source compilation and fixed
constructor cases. Full libc++23 engine compilation is a separate acceptance
scope; this declaration-only change does not require model replay.

## D-064 — Granite 4 Vision projector formatting

Patch 0010 corrects the layer count diagnostic and the type of the block
ID passed to the tensor name formats in `tools/mtmd/clip.cpp`. The b10828
pin, upstream archive and pre-patch tree are unchanged. See
`tests/engine-boundaries/README.md` for the model-free regression.

## D-066 — MiniCPM-V 4.6 window mask

Patch 0011 checks the dense window mask shape before graph reservation in
`tools/mtmd/clip.cpp` and uses `size_t` for allocation and indexing. See
`tests/engine-boundaries/README.md`. The b10828 pin, release archive and
pre-patch tree are unchanged.

## D-067 — RGB input sizing

Patch 0012 validates processed RGB batches in `tools/mtmd/clip.cpp` and uses
one checked stride for allocation and planar copying. The b10828 pin,
upstream archive and pre-patch tree are unchanged. See
`tests/engine-boundaries/README.md` for the regression.

## D-068 — Token embedding copy size

Patch 0013 checks the space for logits and token embeddings and widens
the decode copy count before multiplication in `src/llama-context.cpp`.
The b10828 pin, upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-069 — KV value index count

Patch 0014 widens the transposed V index count and rejects index
tensors whose aligned storage cannot be represented. Graph callers
handle this failure before scheduling. The b10828 pin, upstream
archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-070 — CPU weight repacking

Patch 0015 validates tensor shapes and uses full-width counts when
repacking eight rows of Q4_K or four rows of Q8_0. The b10828 pin,
upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-071 — Image resize filter tables

Patch 0016 checks the kernel width and table capacities before allocating
resize coefficients. Both passes use the same wide offsets as the weight
generator. The b10828 pin, upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-072 — Eight-row Q2_K, Q5_K and Q6_K repacking

Patch 0017 uses the checked layout from 0015 for three more CPU weight
formats. The b10828 pin, upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-073 — Q4_0, IQ4_NL and MXFP4 CPU repacking

Patch 0018 uses the checked layout from 0015 for four-row and eight-row
groups of 32-value blocks. The b10828 pin, upstream archive and pre-patch
tree are unchanged. See `tests/engine-boundaries/README.md` for the regression.

## D-074 — Encoder embedding copy sizes

Patch 0019 checks the shared token count times output width against each
active embedding buffer and the byte limit before encoder transfers.
The b10828 pin, upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-075 — MiniCPM-V position grids

Patch 0020 checks the patch axes before building the legacy and 4.6
merge factor 2 graphs. Patch 0011 already checks the dense mask path.
Position vectors use the validated patch count. Downsampling vectors
use size_t from the first factor. The b10828 pin, upstream archive and
pre-patch tree are unchanged. See `tests/engine-boundaries/README.md`.

## D-076 — Vision projector index grids

Patch 0021 validates the patch count and merge alignment before graph
construction for MiniMax M3, Qwen2.5-VL, EXAONE 4.5 and YoutuVL. Use the
checked count for MiniMax coordinates and both directions of the window
map. The b10828 pin, upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.

## D-077 — Vision patch merge layout

Patch 0022 checks the padded grid, channels and byte strides before
reshaping the vision tensor. Preserve the two permutations and their
axis order. The b10828 pin, upstream archive and pre-patch tree are
unchanged. See `tests/engine-boundaries/README.md` for the regression.

## D-078 — Fused vision QKV views

Patch 0023 validates the projected matrix before splitting each row
into query, key and value views. Keep the existing batch and head order.
The b10828 pin, upstream archive and pre-patch tree are unchanged.
See `tests/engine-boundaries/README.md` for the regression.
