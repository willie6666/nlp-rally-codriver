#!/usr/bin/env bash
# 在本機 nix-shell 裡執行：把 Colab 上的 /content/eval/results 與 bench.log 下載到 eval/results/
# 用法：colab/fetch_results.sh [session，預設 bench]
set -euo pipefail
S=${1:-bench}
cd "$(dirname "$0")/.."
mkdir -p eval/results
printf '%%%%bash\ncd /content/eval && tar czf /content/results.tgz results && cp /content/bench.log results/ 2>/dev/null; tar czf /content/results.tgz results\n' \
  | colab exec -s "$S" --timeout 120 >/dev/null
TGZ=$(mktemp --suffix=.tgz)
trap 'rm -f "$TGZ"' EXIT
colab download -s "$S" /content/results.tgz "$TGZ" >/dev/null
tar xzf "$TGZ" -C eval
ls -la eval/results
