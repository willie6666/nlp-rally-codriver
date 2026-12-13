#!/usr/bin/env bash
# nix-shell 裡：nlu/colab/train_colab.sh <multilingual 或本機模型目錄> <train.jsonl> <out ckpt> [epochs] [micro_batch]
# 成功後釋放 GPU。中途失敗會保留 runtime 供重試，仍會扣運算單元。不重試時請執行 colab stop -s <名字>。
set -euo pipefail
BASE=$1; DATA=$2; OUT=$3; EPOCHS=${4:-1}; MB=${5:-64}
[[ $EPOCHS =~ ^[1-9][0-9]*$ && $MB =~ ^[1-9][0-9]*$ ]] || { echo "輪數與批次大小必須是正整數"; exit 1; }
[[ -s $DATA && -f nlu/train_fast.py && ! -e $OUT ]] || { echo "請檢查訓練檔、工作目錄及輸出路徑（不可覆蓋）"; exit 1; }
S=nlu-$(basename "$OUT" | tr '_' '-')
TMP=$(mktemp -d)
ACTIVE=0
cleanup() {
  rm -rf "$TMP"
  if (( ACTIVE )); then
    echo "!! $S 仍可能在計費。重跑可沿用，不重跑請執行 colab stop -s $S" >&2
  fi
}
trap cleanup EXIT

# 原始模型由雲端下載。接續本機模型時，展開 Hugging Face 快取中的符號連結。
REMOTE_BASE=multilingual
if [[ $BASE != multilingual ]]; then
  [[ -s $BASE/model.safetensors && -s $BASE/rl_agent_config.json ]] || { echo "找不到基底模型"; exit 1; }
  tar -C "$BASE" --exclude=checkpoint_latest -chf "$TMP/base.tar" .
  SUM=$(sha256sum "$TMP/base.tar" | cut -d' ' -f1)
  REMOTE_BASE=/content/base
fi

if colab exec -s "$S" <<< 'print("connected")' >/dev/null 2>&1; then
  echo "== 沿用還活著的 runtime $S"
else
  echo "== 要一台 A100（$(date +%T)）"
  # CLI 會重試暫時性錯誤。失敗時先查是否已分配，避免不斷開新機器。
  if ! colab new -s "$S" --gpu A100 </dev/null; then
    colab sessions </dev/null
    exit 1
  fi
fi
ACTIVE=1
colab exec -s "$S" <<< 'import subprocess; subprocess.run(["nvidia-smi", "--query-gpu=name,memory.total", "--format=csv"], check=True)'

# 只沿用完全相同的模型。stdin 給 colab exec 傳程式碼，不可再重導到 /dev/null。
if [[ $REMOTE_BASE != multilingual ]]; then
  if ! colab exec -s "$S" <<< "import hashlib; assert hashlib.file_digest(open('/content/base.tar', 'rb'), 'sha256').hexdigest() == '$SUM'" >/dev/null 2>&1; then
    split -b 40M -d -a 3 "$TMP/base.tar" "$TMP/base.part."
    parts=("$TMP"/base.part.*)
    for f in "${parts[@]}"; do colab upload -s "$S" "$f" "/content/$(basename "$f").tmp" </dev/null; done
    colab exec -s "$S" --timeout 120 <<PY
import hashlib, pathlib, shutil
parts = [pathlib.Path(f'/content/base.part.{i:03d}.tmp') for i in range(${#parts[@]})]
dest = pathlib.Path('/content/base.tar.new')
with dest.open('wb') as dst:
    for p in parts:
        with p.open('rb') as src:
            shutil.copyfileobj(src, dst)
with dest.open('rb') as f:
    assert hashlib.file_digest(f, 'sha256').hexdigest() == '$SUM'
dest.replace('/content/base.tar')
for p in parts:
    p.unlink()
PY
  fi
fi
colab upload -s "$S" "$DATA" /content/train.jsonl </dev/null
colab upload -s "$S" nlu/train_fast.py /content/train_fast.py </dev/null
colab install -s "$S" laya==0.6.0 </dev/null

echo "== 開始訓練（$(date +%T)）"
colab exec -s "$S" --timeout 900 <<PY
import subprocess, sys, tempfile
with tempfile.TemporaryDirectory() as work:
    base = "$REMOTE_BASE"
    if base != "multilingual":
        base = work
        subprocess.run(["tar", "-xf", "/content/base.tar", "-C", base], check=True)
    subprocess.run([sys.executable, "-u", "/content/train_fast.py", "--data", "/content/train.jsonl",
                    "--base", base, "--out", work + "/out",
                    "--epochs", "$EPOCHS", "--micro-batch", "$MB", "--grad-accum", "1"], check=True)
    subprocess.run(["tar", "--exclude=checkpoint_latest", "-cf", "/content/out.tar", "-C", work, "out"], check=True)
subprocess.run("cd /content && rm -f out.part.[0-9][0-9][0-9] && split -b 40M -d -a 3 out.tar out.part. && sha256sum out.part.[0-9][0-9][0-9] > out.list", shell=True, check=True)
PY
echo "== 下載（$(date +%T)）"
colab download -s "$S" /content/out.list "$TMP/out.list" </dev/null
while read -r hash part; do
  [[ $hash =~ ^[[:xdigit:]]{64}$ && $part =~ ^out\.part\.[0-9]{3}$ ]] || exit 1
  colab download -s "$S" "/content/$part" "$TMP/$part" </dev/null
done < "$TMP/out.list"
(cd "$TMP" && sha256sum --check out.list && cat out.part.??? > out.tar)
mkdir "$TMP/result"
tar -xf "$TMP/out.tar" -C "$TMP/result" --strip-components=1
test -s "$TMP/result/model.safetensors"
mkdir -p "$(dirname "$OUT")"
mv -T "$TMP/result" "$OUT"
colab stop -s "$S" </dev/null
ACTIVE=0
echo "== 完成：$OUT（$(date +%T)）"
