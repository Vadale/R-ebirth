# Native spill encoder

The release sources are the C amalgamation and flatcc headers shipped in
Apache nanoarrow 0.9.0 (CRAN source archive SHA256
`c3b6bff407f0bd57f74991ca88460723e1aacc06747ff6f1eff2fc07a6771a55`).
The local edits set the namespace prefix to `RelmSpill` and route the three
allocator calls inside ArrowMalloc, ArrowRealloc and ArrowFree to the IPC arena.
The ArrowBufferAllocator structure and its callbacks keep their upstream ABI.
The accompanying license and notice texts come from the upstream
`apache-arrow-nanoarrow-0.9.0` tag.

`encode.c` uses the public IPC encoder. Its seven columns and schema
metadata are the relm format version 1 contract. Rust owns the file and
buffers throughout. Private allocator hooks limit flatcc and nanoarrow to
one scratch region per message. A failed operation returns to Rust before
any file write. A subsequent call starts with a fresh region.
