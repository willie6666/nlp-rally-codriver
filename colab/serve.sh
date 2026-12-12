%%bash
set -e
mkdir -p /content/models && cd /content/models
dl() { [ -s "$2" ] || curl -sSL -o "$2" "https://huggingface.co/$1/resolve/main/$2"; ls -la "$2"; }
dl apus-ailab/APUS-Reflex-4B-GGUF APUS-OpenJev-v1-4B-Q8_0.gguf
dl ggml-org/Qwen3.5-4B-GGUF Qwen3.5-4B-Q8_0.gguf
BIN=$(cat /content/llama/BIN); export LD_LIBRARY_PATH=$(cat /content/llama/LDPATH)
pkill -f llama-server || true; sleep 2
start() { setsid nohup "$BIN/llama-server" -m "/content/models/$1" --port "$2" -c 4096 -ngl 999 --host 127.0.0.1 > "/content/models/server-$2.log" 2>&1 < /dev/null & }
start APUS-OpenJev-v1-4B-Q8_0.gguf 8090
start Qwen3.5-4B-Q8_0.gguf 8081

for p in 8090 8081; do
  for i in $(seq 1 120); do curl -sf "http://127.0.0.1:$p/health" >/dev/null && break; echo -n .; sleep 2; done
  echo "port $p: $(curl -s http://127.0.0.1:$p/health)"
done
nvidia-smi --query-gpu=memory.used,memory.total --format=csv
