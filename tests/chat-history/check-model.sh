#!/usr/bin/env bash
# [MODEL] Manual Linux CPU check from the repository root. No downloads of models.
set -euo pipefail

if [[ $# != 1 || ! -f $1 ]]; then
    echo "Usage: bash tests/chat-history/check-model.sh LOCAL_QWEN_GGUF" >&2
    exit 2
fi
model=$1
verify_model() {
    local digest
    digest=$(sha256sum < "$model")
    awk -F, -v hash="${digest%% *}" '
        ($1 == "qwen2.5-0.5b-instruct-q8_0" || $1 == "qwen2.5-1.5b-instruct-q4_k_m") && $3 == hash {
            print $1
            found++
        }
        END { exit found != 1 }
    ' rebirth/inst/models.csv
}
alias_before=$(verify_model) || { echo "Expected a registered Qwen2.5 GGUF." >&2; exit 1; }
echo "$alias_before"

# Keep the executable outside the package. Ask the same Cargo build to supply
# the static archives its Rust library needs, without guessing a build hash.
target=${CARGO_TARGET_DIR:-"$PWD/target/chat-history"}
if [[ $target != /* ]]; then target="$PWD/$target"; fi
export RELM_NATIVE_LIB_DIR="$target/chat-native"
cargo build --locked --manifest-path rebirth/src/rust/Cargo.toml \
    --target-dir "$target" -p rebirth-llm
rustc --edition 2021 tests/chat-history/qwen.rs \
    --extern rebirth_llm="$target/debug/librebirth_llm.rlib" \
    -L "dependency=$target/debug/deps" -L "native=$RELM_NATIVE_LIB_DIR" \
    -o "$target/debug/check-chat"
"$target/debug/check-chat" "$model"
[[ $(verify_model) == "$alias_before" ]] || { echo "Model changed during check." >&2; exit 1; }
