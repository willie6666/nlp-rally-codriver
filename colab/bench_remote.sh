#!/usr/bin/env bash
# 在 Colab VM 上執行（由 colab/bench.sh 上傳後以背景啟動）：
# 依 models.tsv 逐一下載模型、啟動 llama-server、跑 run_eval.py，最後印出 BENCH DONE。
# 預設不指定 -ngl，讓 llama.cpp 的 --fit 自動決定多少層放 GPU（顯存不夠時會把部分層放 CPU）
# 進度看 /content/bench.log，結果在 /content/eval/results/。
set -u
ROOT=/content
BIN=$(cat $ROOT/llama/BIN)
export LD_LIBRARY_PATH=$(cat $ROOT/llama/LDPATH)
PORT=8090
mkdir -p $ROOT/models $ROOT/eval/results
MODELS=$(grep -v '^#' $ROOT/colab/models.tsv)

# 背景下載：依序下載所有模型，完成後建立 .done 標記
(
  echo "$MODELS" | while IFS=$'\t' read -r name repo file fmt fb; do
    if [ ! -s "$ROOT/models/$file" ]; then
      curl -sSL --retry 3 -o "$ROOT/models/$file.part" "https://huggingface.co/$repo/resolve/main/$file" \
        && mv "$ROOT/models/$file.part" "$ROOT/models/$file"
    fi
    touch "$ROOT/models/$file.done"
    echo "[download] $file $(du -h "$ROOT/models/$file" 2>/dev/null | cut -f1)"
  done
) &

start_server() {  # $1=file $2=額外參數
  pkill -f llama-server; sleep 2
  # shellcheck disable=SC2086
  setsid nohup "$BIN/llama-server" -m "$ROOT/models/$1" --port $PORT -c 4096 -np 1 \
    --host 127.0.0.1 $2 > "$ROOT/models/server-$1.log" 2>&1 < /dev/null &
  for _ in $(seq 1 300); do
    curl -sf "http://127.0.0.1:$PORT/health" >/dev/null && return 0
    pgrep -f llama-server >/dev/null || return 1
    sleep 2
  done
  return 1
}

echo "$MODELS" | while IFS=$'\t' read -r name repo file fmt fb; do
  while [ ! -f "$ROOT/models/$file.done" ]; do sleep 5; done
  if [ ! -s "$ROOT/models/$file" ]; then echo "[$name] 下載失敗，略過"; continue; fi
  echo "[$name] 啟動 server"
  if ! start_server "$file" ""; then
    echo "[$name] 啟動失敗：$(tail -3 "$ROOT/models/server-$file.log" | tr '\n' ' ')"
    if [ "$fb" != "-" ] && start_server "$file" "$fb"; then
      echo "[$name] 改用退路參數 $fb 啟動成功"
      name="$name-cpumoe"
    else
      echo "[$name] 退路也失敗，略過"; continue
    fi
  fi
  nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader | sed "s/^/[$name] GPU /"
  (cd $ROOT/eval && python3 run_eval.py --name "$name" --url "http://127.0.0.1:$PORT" --fmt "$fmt" --out results) \
    || echo "[$name] 評測失敗"
done
pkill -f llama-server
echo "BENCH DONE"
