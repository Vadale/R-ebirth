#!/usr/bin/env python3
"""Compare the bundled IPC C sources against the pinned nanoarrow CRAN archive."""
import argparse
import hashlib
from pathlib import Path
import tarfile

SOURCE_SHA256 = "c3b6bff407f0bd57f74991ca88460723e1aacc06747ff6f1eff2fc07a6771a55"
ROOT = Path(__file__).resolve().parents[1]
UPSTREAM = ROOT / "rebirth/src/rust/rebirth-llm/native/ipc/upstream"
EDITS = {
    "nanoarrow.h": [(b"#define NANOARROW_NAMESPACE RPkg", b"#define NANOARROW_NAMESPACE RelmSpill")],
    "nanoarrow.c": [
        (b"return malloc(size);", b"return relm_ipc_alloc(size);"),
        (b"return realloc(ptr, size);", b"return relm_ipc_resize(ptr, size);"),
        (b"void ArrowFree(void* ptr) { free(ptr); }",
         b"void ArrowFree(void* ptr) { relm_ipc_free(ptr); }"),
    ],
}


def verify(archive):
    if hashlib.sha256(archive.read_bytes()).hexdigest() != SOURCE_SHA256:
        raise ValueError("Unexpected nanoarrow source archive")
    with tarfile.open(archive, "r:gz") as tar:
        names = {m.name.removeprefix("nanoarrow/src/") for m in tar.getmembers()
                 if m.isfile() and m.name.startswith("nanoarrow/src/flatcc/") and m.name.endswith(".h")}
        names.update(["nanoarrow.c", "nanoarrow.h", "nanoarrow_ipc.c", "nanoarrow_ipc.h", "flatcc.c"])
        actual = {p.relative_to(UPSTREAM).as_posix() for p in UPSTREAM.rglob("*")
                  if p.is_file() and p.suffix in {".c", ".h"}}
        if actual != names:
            raise ValueError(f"Different bundled source names: {actual ^ names}")
        for name in sorted(names):
            data = tar.extractfile("nanoarrow/src/" + name).read()
            for old, new in EDITS.get(name, []):
                if data.count(old) != 1:
                    raise ValueError(f"Allocator/namespace patch context changed in {name}")
                data = data.replace(old, new)
            if (UPSTREAM / name).read_bytes() != data:
                raise ValueError(f"Unexpected source change in {name}")
    print(f"Verified {len(names)} nanoarrow and flatcc sources")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    verify(parser.parse_args().archive)
