#!/usr/bin/env bash
# From the repository root on Linux. No model or R installation needed.
set -euo pipefail

target=${CARGO_TARGET_DIR:-"$PWD/target/chat-history"}
if [[ $target != /* ]]; then target="$PWD/$target"; fi

# Let Cargo select the matching engine, transitive crates and native archives.
# Expose the worker as an example in a private view of the locked workspace.
# The package tree itself must never gain an example or a new dependency.
src="$PWD/rebirth/src"
workspace="$target/qwen-build/rust"
engine="$workspace/rebirth-llm"
mkdir -p "$engine/examples"
ln -sfnT "$src/llama.cpp" "$workspace/../llama.cpp"
ln -sfn "$src/rust"/{Cargo.toml,Cargo.lock,rebirth-ffi} "$workspace/"
ln -sfn "$src/rust/rebirth-llm"/{Cargo.toml,build.rs,build_support.rs,native,src,tests} "$engine/"
ln -sfnT "$PWD/examples/qwen-chat/turn.rs" "$engine/examples/qwen-turn.rs"

args=(--locked --manifest-path "$workspace/Cargo.toml" --target-dir "$target/qwen-build/target"
      -p rebirth-llm --example qwen-turn)
cargo test "${args[@]}"
cargo rustc "${args[@]}" -- -D warnings
cp "$target/qwen-build/target/debug/examples/qwen-turn" "$target/qwen-turn"
