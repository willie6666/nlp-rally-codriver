#!/usr/bin/env bash
# 在 Colab A100 上微調（跟本機同時跑另一組設定）。用法（nix-shell 裡）：
#   nlu/colab/train_colab.sh <base ckpt> <train.jsonl> <out ckpt> [epochs] [micro_batch]
# 要拿 A100 可能要等一段時間，所以拿到的 runtime 會留著：中途失敗不釋放，重跑同一個 <out ckpt> 會接著用
# （已上傳的檔案也不重傳）；訓練成功下載完才釋放。失敗後不打算重跑要自己 `colab stop -s <名字>`，閒置也會扣運算單元。
set -euo pipefail
BASE=$1; DATA=$2; OUT=$3; EPOCHS=${4:-1}; MB=${5:-64}
S=nlu-$(basename "$OUT" | tr '_' '-')
TMP=$(mktemp -d)
OK=0
trap 'rm -rf "$TMP"; if [ $OK = 1 ]; then colab stop -s "$S" </dev/null || true;
      else echo "!! 失敗，runtime $S 還留著：修好後重跑同樣指令會接著用；不用了請 colab stop -s $S"; fi' EXIT
rexists() {  # 遠端檔案在不在
  echo "import os,sys; sys.exit(0 if os.path.exists('$1') else 3)" | colab exec -s "$S" </dev/null >/dev/null 2>&1
}

echo "== 打包 $BASE（不含 checkpoint_latest）+ $DATA"
tar -C "$(dirname "$BASE")" --exclude=checkpoint_latest -cf "$TMP/base.tar" "$(basename "$BASE")"
cp "$DATA" "$TMP/train.jsonl"

if echo 'print(1)' | colab exec -s "$S" </dev/null >/dev/null 2>&1; then
  echo "== 沿用還活著的 runtime $S"
else
  echo "== 要一台 A100（$(date +%T)）"
  until colab new -s "$S" --gpu A100 </dev/null; do echo "   還沒拿到，60 秒後再試"; sleep 60; done
  echo "== 拿到了（$(date +%T)）"
fi
echo '!nvidia-smi --query-gpu=name,memory.total --format=csv' | colab exec -s "$S" </dev/null || true

# Colab 的上傳／下載一次只能傳小檔案（650MB 會 400），切成 40MB 一塊
if rexists /content/base.tar; then echo "== base.tar 已在遠端"; else
  split -b 40M -d -a 3 "$TMP/base.tar" "$TMP/base.part."
  for f in "$TMP"/base.part.*; do colab upload -s "$S" "$f" "/content/$(basename "$f").tmp" </dev/null; done
  echo 'import subprocess; subprocess.run("cat /content/base.part.*.tmp > /content/base.tar.new && rm /content/base.part.*.tmp && mv /content/base.tar.new /content/base.tar", shell=True, check=True)' \
    | colab exec -s "$S" </dev/null
fi
colab upload -s "$S" "$TMP/train.jsonl" /content/train.jsonl </dev/null
colab upload -s "$S" nlu/train_fast.py /content/train_fast.py </dev/null
colab install -s "$S" laya==0.6.0 </dev/null

cat > "$TMP/job.py" <<PY
import subprocess, sys
subprocess.run(["tar", "-xf", "/content/base.tar", "-C", "/content"], check=True)
r = subprocess.run([sys.executable, "/content/train_fast.py", "--data", "/content/train.jsonl",
                    "--base", "/content/$(basename "$BASE")", "--out", "/content/out",
                    "--epochs", "$EPOCHS", "--micro-batch", "$MB", "--grad-accum", "1"])
if r.returncode: sys.exit(r.returncode)
subprocess.run(["tar", "--exclude=checkpoint_latest", "-cf", "/content/out.tar", "-C", "/content", "out"], check=True)
subprocess.run("cd /content && split -b 40M -d -a 3 out.tar out.part. && ls out.part.* > out.list", shell=True, check=True)
PY
echo "== 開始訓練（$(date +%T)）"
colab exec -s "$S" -f "$TMP/job.py" </dev/null
echo "== 下載（$(date +%T)）"
colab download -s "$S" /content/out.list "$TMP/out.list" </dev/null
for f in $(cat "$TMP/out.list"); do colab download -s "$S" "/content/$f" "$TMP/$f" </dev/null; done
cat $(sed "s|^|$TMP/|" "$TMP/out.list") > "$TMP/out.tar"
rm -rf "$OUT"; mkdir -p "$OUT"; tar -xf "$TMP/out.tar" -C "$OUT" --strip-components=1
OK=1
echo "== 完成：$OUT（$(date +%T)）"
