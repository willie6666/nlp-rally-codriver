#!/usr/bin/env bash
# 在本機 nix-shell 裡執行：上傳 eval/ 並在 Colab session 執行指定腳本
# 用法：colab/run_eval.sh [腳本，預設 smoke.py] [session，預設 eval]
# 端點：APUS-Reflex-4B 在 8090，Qwen3.5-4B 在 8081（見 colab/serve.sh）
set -euo pipefail
SCRIPT=${1:-smoke.py}
S=${2:-eval}
printf '%%%%bash\nmkdir -p /content/eval\n' | colab exec -s "$S" --timeout 120 >/dev/null
for f in eval/*.py eval/*.json; do
  colab upload -s "$S" "$f" "/content/$f" >/dev/null
done
printf '%%%%bash\ncd /content/eval && python3 %s apus=http://127.0.0.1:8090 qwen=http://127.0.0.1:8081\n' "$SCRIPT" \
  | colab exec -s "$S" --timeout 300
