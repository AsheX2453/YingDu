#!/bin/bash
set -euo pipefail
vendor="$1"
mkdir -p "$vendor"
cd "$vendor"
model="Qwen3-1.7B-Q4_K_M.gguf"
download() {
    local file="$1" uri="$2" sha="$3"
    if [[ ! -e "$file" ]]; then
        curl --fail --location --retry 2 --output "$file.part" "$uri"
        printf '%s  %s\n' "$sha" "$file.part" | shasum -a 256 -c -
        mv "$file.part" "$file"
    else
        printf '%s  %s\n' "$sha" "$file" | shasum -a 256 -c -
    fi
}
download "$model" "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/$model" \
    b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897
download llama-xcframework.zip "https://github.com/ggml-org/llama.cpp/releases/download/b13146/llama-b13146-xcframework.zip" \
    c28174b5cec0a4b56c2cb82f46d33edfbff1eb8616fe3b880c77debab5bbef7f
unzip -qo llama-xcframework.zip 'build-apple/llama.xcframework/macos-arm64_x86_64/*'
