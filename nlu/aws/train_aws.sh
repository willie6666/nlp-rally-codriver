#!/usr/bin/env bash
# 開一台 AWS GPU VM 微調 Laya，做完把 VM 刪掉（terminate）。用法（nix-shell 裡，先 `aws login`）：
#   nlu/aws/train_aws.sh <multilingual 或本機模型目錄> <train.jsonl> <out ckpt> [epochs] [micro_batch]
# 機型：g6e.xlarge（L40S 48GB，約 1.9 USD/小時）→ 拿不到改 g5.xlarge（A10G 24GB）→ g6.xlarge（L4 24GB）。
# 保險：VM 開機 4 小時後自己關機並刪除，就算這支腳本中途死掉也不會一直計費。
set -euo pipefail
BASE=$1; DATA=$2; OUT=$3; EPOCHS=${4:-1}; MB=${5:-64}
[[ $EPOCHS =~ ^[1-9][0-9]*$ && $MB =~ ^[1-9][0-9]*$ ]] || { echo "輪數與批次大小必須是正整數"; exit 1; }
[[ -s $DATA && -f nlu/train_fast.py && ! -e $OUT ]] || { echo "請檢查訓練檔、工作目錄及輸出路徑（不可覆蓋）"; exit 1; }
# 先讀目前區域的實際配額，避免配額不足時還建立 SSH 金鑰和安全群組。
QUOTA=$(aws service-quotas get-service-quota --service-code ec2 --quota-code L-DB2E81BA --query Quota.Value --output text)
if ! awk -v q="$QUOTA" 'BEGIN { exit !(q + 0 >= 4) }'; then
  echo "On-Demand G/VT 配額 $QUOTA vCPU，至少需要 4 vCPU。未建立資源。"
  exit 1
fi
NAME=nlu-train
KEY=$HOME/.ssh/$NAME-aws.pem
TYPES=(g6e.xlarge g5.xlarge g6.xlarge)
TMP=$(mktemp -d)
IID=""
cleanup() {
  if [ -n "$IID" ]; then echo "== 刪除 VM $IID"; aws ec2 terminate-instances --instance-ids "$IID" >/dev/null || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

REMOTE_BASE=multilingual
UPLOAD=("$TMP/train.jsonl" nlu/train_fast.py)
if [[ $BASE != multilingual ]]; then
  [[ -s $BASE/model.safetensors && -s $BASE/rl_agent_config.json ]] || { echo "找不到基底模型"; exit 1; }
  tar -C "$BASE" --exclude=checkpoint_latest -chf "$TMP/base.tar" .
  REMOTE_BASE=./base
  UPLOAD+=("$TMP/base.tar")
fi
cp "$DATA" "$TMP/train.jsonl"

# 金鑰（只存在本機）與只開 SSH 給自己 IP 的防火牆
if [ ! -f "$KEY" ]; then
  mkdir -p "$HOME/.ssh"
  (umask 077; aws ec2 create-key-pair --key-name "$NAME" --query KeyMaterial --output text > "$TMP/key")
  mv "$TMP/key" "$KEY"
fi
SG=$(aws ec2 describe-security-groups --filters Name=group-name,Values=$NAME --query 'SecurityGroups[0].GroupId' --output text)
if [ "$SG" = "None" ]; then
  SG=$(aws ec2 create-security-group --group-name $NAME --description "nlu training ssh" --query GroupId --output text)
fi
MYIP=$(curl -s https://checkip.amazonaws.com)
aws ec2 authorize-security-group-ingress --group-id "$SG" --protocol tcp --port 22 --cidr "$MYIP/32" >/dev/null 2>&1 || true

AMI=$(aws ssm get-parameter --name /aws/service/deeplearning/ami/x86_64/base-oss-nvidia-driver-gpu-ubuntu-22.04/latest/ami-id --query Parameter.Value --output text)
echo "== AMI $AMI"
for T in "${TYPES[@]}"; do
  echo "== 開 $T（$(date +%T)）"
  if IID=$(aws ec2 run-instances --image-id "$AMI" --instance-type "$T" --key-name $NAME --security-group-ids "$SG" \
      --instance-initiated-shutdown-behavior terminate \
      --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=100,VolumeType=gp3,DeleteOnTermination=true}' \
      --user-data $'#!/bin/bash\nshutdown -h +240' \
      --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$NAME}]" \
      --query 'Instances[0].InstanceId' --output text 2>"$TMP/err"); then break; fi
  IID=""; cat "$TMP/err"
done
[ -n "$IID" ] || { echo "三種機型都開不起來（多半是 GPU 配額 0，要去 Service Quotas 申請）"; exit 1; }
aws ec2 wait instance-running --instance-ids "$IID"
IP=$(aws ec2 describe-instances --instance-ids "$IID" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
echo "== $IID $IP（$(date +%T)）"
SSH=(ssh -i "$KEY" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$TMP/known" -o ConnectTimeout=10 ubuntu@"$IP")
for i in {1..30}; do
  if "${SSH[@]}" true 2>/dev/null; then break; fi
  if (( i == 30 )); then echo "SSH 連線逾時"; exit 1; fi
  sleep 10
done
"${SSH[@]}" nvidia-smi --query-gpu=name,memory.total --format=csv

scp -i "$KEY" -o UserKnownHostsFile="$TMP/known" "${UPLOAD[@]}" ubuntu@"$IP":
"${SSH[@]}" bash -s <<SH
set -euo pipefail
if [[ "$REMOTE_BASE" != multilingual ]]; then mkdir base; tar -xf base.tar -C base; fi
curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null
export PATH=\$HOME/.local/bin:\$PATH
uv venv -q -p 3.12 venv && . venv/bin/activate && uv pip install -q laya==0.6.0
echo "== 開始訓練（\$(date +%T)）"
python train_fast.py --data train.jsonl --base "$REMOTE_BASE" --out out --epochs $EPOCHS --micro-batch $MB --grad-accum 1
tar --exclude=checkpoint_latest -cf out.tar out
SH
echo "== 下載（$(date +%T)）"
scp -i "$KEY" -o UserKnownHostsFile="$TMP/known" ubuntu@"$IP":out.tar "$TMP/out.tar"
mkdir "$TMP/result"
tar -xf "$TMP/out.tar" -C "$TMP/result" --strip-components=1
test -s "$TMP/result/model.safetensors"
mkdir -p "$(dirname "$OUT")"
mv -T "$TMP/result" "$OUT"
echo "== 完成：$OUT（$(date +%T)）"
