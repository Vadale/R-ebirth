#!/usr/bin/env bash
# From the repository root on Linux. No model or R installation needed.
set -euo pipefail

target=${CARGO_TARGET_DIR:-"$PWD/target/chat-history"}
if [[ $target != /* ]]; then target="$PWD/$target"; fi
export RELM_NATIVE_LIB_DIR="$target/chat-native"
cargo build --locked --manifest-path rebirth/src/rust/Cargo.toml \
    --target-dir "$target" -p rebirth-llm
compile() {
    rustc --edition 2021 -D warnings examples/qwen-chat/turn.rs \
        --extern rebirth_llm="$target/debug/librebirth_llm.rlib" \
        -L "dependency=$target/debug/deps" -L "native=$RELM_NATIVE_LIB_DIR" "$@"
}
compile --test -o "$target/qwen-turn-tests"
"$target/qwen-turn-tests"
compile -o "$target/qwen-turn"
