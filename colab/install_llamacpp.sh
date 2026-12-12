%%bash
set -e
TAG=b13171
BASE=https://github.com/ggml-org/llama.cpp/releases/download/$TAG
mkdir -p /content/llama && cd /content/llama
for f in llama-$TAG-bin-ubuntu-cuda-12.8-x64.tar.gz cudart-llama-$TAG-bin-ubuntu-cuda-12.8-x64.tar.gz; do
  [ -f "$f" ] || curl -sSL -o "$f" "$BASE/$f"
  tar xzf "$f"
done
BIN=$(dirname "$(find /content/llama -name llama-server -type f | head -1)")
echo "BIN=$BIN"
echo "$BIN" > /content/llama/BIN
export LD_LIBRARY_PATH=$BIN:$(find /content/llama -name 'libcudart.so*' -printf '%h\n' | sort -u | tr '\n' ':')$LD_LIBRARY_PATH
echo "$LD_LIBRARY_PATH" > /content/llama/LDPATH
"$BIN/llama-server" --version 2>&1 | tail -3
"$BIN/llama-server" --list-devices 2>&1 | tail -5
