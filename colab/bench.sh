#!/usr/bin/env bash
# 在本機 nix-shell 裡執行：把 eval/ 與 colab/ 打包上傳到 Colab session，背景啟動 bench_remote.sh。
# 用法：colab/bench.sh [session，預設 bench]
#   進度：printf '%%%%bash\ntail -20 /content/bench.log\n' | colab exec -s bench
#   取回：colab/fetch_results.sh bench
set -euo pipefail
S=${1:-bench}
cd "$(dirname "$0")/.."
TGZ=$(mktemp --suffix=.tgz)
trap 'rm -f "$TGZ"' EXIT
tar czf "$TGZ" --exclude=__pycache__ --exclude=results eval colab
colab upload -s "$S" "$TGZ" /content/bundle.tgz >/dev/null
printf '%%%%bash\ncd /content && tar xzf bundle.tgz && (setsid nohup bash colab/bench_remote.sh > bench.log 2>&1 < /dev/null &) && sleep 3 && cat bench.log\n' \
  | colab exec -s "$S" --timeout 120
