# relm package dependencies

This inventory compares the published CRAN 0.6.4 source archive with development
version 0.6.4.9000 at `ae93b82c`. Both versions ship the Rust sources needed for
an offline package build. [Development source](https://github.com/Vadale/R-ebirth/tree/ae93b82cfba0987a887632ffb13473c9c674e430)

| Rust dependency measure | CRAN 0.6.4 | Development |
| --- | ---: | ---: |
| Direct external normal dependencies across the two workspace crates | 6 | 3 |
| Direct external build dependencies | 1 | 1 |
| External name/version pairs in both the lockfile and the vendor archive | 81 | 22 |
| External name/version pairs selected by the default Linux package build | 49 | 21 |
| Compressed Cargo sources (`src/rust/vendor.tar.xz`), bytes | 3,737,100 | 948,848 |

The Cargo archive shrank by 2,788,252 bytes (74.6%). The previous spill writer
used the Rust crates `arrow-array`, `arrow-schema` and `arrow-ipc`, which
brought in `chrono`. The current writer uses bundled Apache nanoarrow C 0.9.0
and flatcc for Arrow IPC. Both those sources and the pinned llama.cpp/ggml
engine live outside the Cargo archive. The R package still uses nanoarrow to
read spilled traces. [Spill encoder](../rebirth/src/rust/rebirth-llm/native/ipc/README.md) · [Engine provenance](../rebirth/src/llama.cpp/VENDORING.md)

## What the package needs

| Role | Dependencies in 0.6.4.9000 | Use |
| --- | --- | --- |
| R imports | `methods` (ships with R), `nanoarrow` | R objects and external pointers, lazy reading of Arrow IPC streams |
| R suggests for optional functionality | `later` and `promises` for async generation, `glmnet` for probes, `uwot` and `dbscan` for topic modelling | Installed for the corresponding workflow |
| R suggests for tests and documentation | `testthat`, `quarto` | Package tests and vignette building |
| Rust interface to R | Direct `extendr-api`. Transitive `extendr-ffi`, `extendr-macros`, `readonly`, `paste`, `once_cell`, `lazy_static` | R integration, macro expansion and supporting utilities. The offline archive includes the owned extendr lookup patch. |
| Macro support | `proc-macro2`, `quote`, `syn`, `unicode-ident` | Parse and generate Rust code at compile time |
| Structured output | Direct `serde`, `serde_json` (both with `std`). Transitive `serde_core`, `itoa`, `memchr`, `zmij` | Schema handling, JSON parsing and formatting. The update to `serde_json` 1.0.157 replaced `ryu` with `zmij`. |
| Native compilation | Direct build dependency `cmake`. Transitive `cc`, `find-msvc-tools`, `shlex` | Build and configure native code. The `cmake` crate invokes the system CMake executable. |
| Locked and shipped outside the default Linux build | `serde_derive` | The `serde_core` manifest pins it under `cfg(any())`, which selects no target. |

The two workspace crates are `rebirth-ffi` and `rebirth-llm`. The package
declares R ≥ 4.5.0, Cargo and rustc ≥ 1.85.0, CMake ≥ 3.28 and xz.
[R package metadata](../rebirth/DESCRIPTION) · [FFI manifest](../rebirth/src/rust/rebirth-ffi/Cargo.toml) · [Engine manifest](../rebirth/src/rust/rebirth-llm/Cargo.toml) · [extendr patch](../vendor/extendr/README.md)

**Maintenance decision.** Retain the listed dependencies for their current
consumers. `rebirth-ffi → extendr-api 0.9.0 → paste 1.0.15` pulls in the
compile-time macro. RustSec classifies it as unmaintained. Revisit this
dependency when reviewing an extendr update. The existing cargo-deny exception
is specific to that advisory. The nightly cargo-audit job keeps the notice
visible and rejects vulnerabilities and unsound advisories. Both scanners are
maintainer tools installed by CI.
[RustSec notice](https://rustsec.org/advisories/RUSTSEC-2024-0436.html) · [Policy](../rebirth/src/rust/deny.toml) · [Nightly checks](../.github/workflows/nightly-supply-chain.yaml)

## Reproduce the counts

The CRAN 0.6.4 source archive used here has SHA-256
`5348de703ca96e1fdc90814f8ab76e94c579e30bc3a65d61a8e7727c2124075a`.
For each package, the external name/version pairs in `src/rust/Cargo.lock`
matched the package names and versions in the bundled crate manifests.
CRAN 0.6.4 has 80 distinct external names across its 81 entries.

From the `src` directory of a freshly unpacked source package, use Cargo 1.85
to count the normal and build dependencies selected for Linux x86-64.

```bash
set -e -o pipefail
tar -xf rust/vendor.tar.xz
cargo --config rust/vendor-config.toml tree --manifest-path rust/Cargo.toml \
  --locked --offline --target x86_64-unknown-linux-gnu -p rebirth-ffi \
  -e normal,build --prefix none --format '{p}' |
  awk '$1 != "rebirth-ffi" && $1 != "rebirth-llm" {print $1, $2}' |
  sort -u | wc -l
```

An earlier inventory traversed the normal and build edges from `rebirth-ffi`
in `cargo metadata --format-version 1 --offline --locked --filter-platform x86_64-unknown-linux-gnu`. That method
gives 54 and 21. For 0.6.4 its resolved graph also includes the
`ahash/compile-time-rng` route through `const-random`, `const-random-macro`,
`crunchy`, `getrandom` 0.2.17 and `tiny-keccak`. The package-scoped
`cargo tree` command above excludes those five entries.
