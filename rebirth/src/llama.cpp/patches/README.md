# patches/

Provenance diffs for the vendored llama.cpp (DECISIONS.md D-006, D-012, D-015;
ARCHITECTURE.md §5). **The patches are applied to the committed `src/llama.cpp/`
tree** (D-015) — `build.rs` compiles the tree as-is, with no build-time patch
step and no diff-applier dependency (CRAN/`R CMD INSTALL`-robust). Each `*.diff`
here is the human-readable delta of the committed tree against pristine upstream
`b10828`, kept so the quarterly `vendor-bump` skill stays mechanical.

Paths in each diff are relative to `rebirth/src/llama.cpp/` (`git diff
--relative`), so from this directory's parent:

```sh
git apply    patches/<name>.diff   # re-apply to a fresh upstream checkout
git apply -R patches/<name>.diff   # revert to pristine upstream
```

## Applied patches

| Patch | Files/hunks | ADR |
|---|---|---|
| `0001-rebirth-wp5-ablation-intervene.diff` | 7 files, 14 hunks — `llama_adapter_intervene` at `build_cvec` for `llm_ablate()` | D-012 / D-016 |

| `0003-ggml-graph-size-offsets.diff` | One graph-storage sizing function | D-039 |
| `0004-cpu-callback-signatures.diff` | Seven CPU callback adapters and assignments | D-040 |

Every WP5 hunk also carries an inline `rebirth WP5` code comment
stating why it exists. The un-intervened forward pass is byte-identical to the
unpatched build: the `intervene->apply_to` no-op emits no graph node. The
existing synthetic goldens must pass unchanged on every bump. Patch 0002 is
retired under D-032 because b10828 provides the library-only mtmd build upstream.

| `0007-gguf-cerrno.diff` | Direct `<cerrno>` include for the existing file-open error diagnostic | D-058 |

## Integrity

`verify_vendored_tree.sh` asserts, and CI runs (the `vendored-tree` job):

- **G4 (D-008):** the committed tree hashes to `VENDORING.md`'s post-patch SHA.
- **Coherence (D-015):** reverse-applying `*.diff` reproduces the pre-patch SHA.

`VENDORING.md` records all three SHAs (upstream tarball, pre-patch tree,
post-patch tree). WP4 added zero patches (observation is zero-patch, D-012); this
WP5 ablation hook is the project's first vendored patch.

- `0008-engine-boundaries.diff`: D-059 narrow upstream safety backports for
  candidate recursion, M-RoPE merge tiles and Metal scalar index widths. The
  source-derived regressions run in the existing Rust Linux/native Mac jobs.
  This is not an engine version update or a regenerated numerical oracle.

- `0009-standard-header-dependencies.diff`: D-061 direct `<cstdlib>` dependencies
  in the graph header, memory mapping and vocabulary. Standard environment,
  allocation and integer-conversion calls are qualified. This preserves behavior
  and supports libc++23 without restoring removed transitive includes or changing
  compiler flags. See `tests/cran/README-engine-headers.md` for the regression.

- `0010-granite-format.diff` (D-064) supplies the missing function name and
  correctly typed sizes in the Granite 4 Vision diagnostic. The second hunk
  passes bounded block IDs as `int` to the shared tensor name formats.

- `0011-minicpm-window-mask.diff` (D-066) checks the MiniCPM-V 4.6 dense
  mask before graph reservation and uses `size_t` for its allocation and
  offsets. Merge factor 2 skips the mask.

- `0012-rgb-input.diff` (D-067) validates the dimensions and buffer sizes
  of processed RGB images before graph construction. Allocation and planar
  copying use the same checked stride in float elements.

- `0013-embedding-copy.diff` (D-068) checks the byte range for logits
  and token embeddings before reserving output space and computes the
  unpooled decode copy length in `size_t` from the first factor.

- `0014-kv-index.diff` (D-069) computes the V index count in 64 bits,
  checks aligned I64 storage and propagates failure through graph
  construction before calling the scheduler or optimizer.

- `0015-cpu-repack.diff` (D-070) checks dimensions before CPU buffer
  selection and keeps block counts, offsets and strides in `size_t`
  for eight-row Q4_K and four-row Q8_0.

- `0016-resize-weights.diff` (D-071) checks the per-axis filter layout
  before allocating resize coefficients and uses `size_t` for table
  lengths and offsets in both passes.

- `0017-cpu-k-repack.diff` (D-072) validates tensor dimensions and
  byte counts for eight-row Q2_K, Q5_K and Q6_K CPU repacking. A shared
  loop uses `size_t` for row, column and group offsets.

- `0018-cpu-32-repack.diff` (D-073) shares a checked loop for four-row
  and eight-row Q4_0, IQ4_NL and MXFP4 repacking. Validate complete
  blocks and row groups before selecting each path.

- `0019-encoder-embeddings.diff` (D-074) widens the encoder token
  count before multiplication and checks the byte range and the
  capacities of both active outputs before copying.

- `0020-minicpm-grid.diff` (D-075) checks the fixed position table limits
  on both mask-free MiniCPM-V paths before graph construction. Reuse
  the patch count for positions and size downsampling vectors in `size_t`.

- `0021-vision-index-grids.diff` (D-076) checks grid alignment and
  position counts before graph construction. Reuse the patch count for
  MiniMax M3 coordinate reservations and the tile count for both window
  maps. Keep mask lengths and row offsets in `size_t`.

- `0022-vision-merge-layout.diff` (D-077) checks padded dimensions and
  byte strides before the first reshape in `build_patch_merge_permute`.
  Keep channel products in 64 bits and preserve the original tile order.

- `0023-vision-fused-qkv.diff` (D-078) validates the projected matrix
  and computes the fused attention offsets from a 64-bit head product
  before creating the three views in `build_vit`.
