#!/bin/zsh
# Downloads the local LLM runtime (llama.cpp) and the cleanup model (Qwen3-4B-Instruct, Q4_K_M, ~2.5 GB).
# The speech model (Parakeet v3, ~470 MB) is downloaded by the app itself on first launch.
#
# Every download is checked against a pinned SHA-256 before it's used. The hashes are the ones the
# publishers list: GitHub's release asset digest for llama.cpp, Hugging Face's LFS hash for the model.
set -euo pipefail

LLAMA_BUILD="b11739"
LLAMA_SHA256="a2073ed1aa00904d408a6694429aa9b6dcf4949c2683206c403930849ce222ac"
MODEL_FILE="Qwen3-4B-Instruct-2507-Q4_K_M.gguf"
MODEL_URL="https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/main/$MODEL_FILE"
MODEL_SHA256="3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597"
SUPPORT="$HOME/Library/Application Support/LocalFlow"

verify() {  # verify <file> <expected sha256>
  local actual
  actual=$(shasum -a 256 "$1" | cut -d' ' -f1)
  if [[ "$actual" != "$2" ]]; then
    echo "error: checksum mismatch for $1" >&2
    echo "  expected $2" >&2
    echo "  got      $actual" >&2
    rm -f "$1"
    exit 1
  fi
}

mkdir -p "$SUPPORT/llama" "$SUPPORT/models"

if [[ ! -x "$SUPPORT/llama/llama-server" ]]; then
  echo "Downloading llama.cpp $LLAMA_BUILD…"
  tmp=$(mktemp -d)
  curl -fL --progress-bar -o "$tmp/llama.tar.gz" \
    "https://github.com/ggml-org/llama.cpp/releases/download/$LLAMA_BUILD/llama-$LLAMA_BUILD-bin-macos-arm64.tar.gz"
  verify "$tmp/llama.tar.gz" "$LLAMA_SHA256"
  tar -xzf "$tmp/llama.tar.gz" -C "$tmp"
  server=$(find "$tmp" -name llama-server -type f | head -1)
  # llama-server needs the dylibs that ship next to it.
  cp -R "$(dirname "$server")"/. "$SUPPORT/llama/"
  rm -rf "$tmp"
fi

if [[ ! -f "$SUPPORT/models/$MODEL_FILE" ]]; then
  echo "Downloading Qwen3-4B-Instruct (Q4_K_M, ~2.5 GB)…"
  curl -fL --progress-bar -C - -o "$SUPPORT/models/$MODEL_FILE.part" "$MODEL_URL"
  verify "$SUPPORT/models/$MODEL_FILE.part" "$MODEL_SHA256"
  mv "$SUPPORT/models/$MODEL_FILE.part" "$SUPPORT/models/$MODEL_FILE"
fi

echo "Setup complete: $SUPPORT"
