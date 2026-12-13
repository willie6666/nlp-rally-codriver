#!/usr/bin/env bash
# 開一台 AWS GPU VM 微調 Laya，做完把 VM 刪掉（terminate）。用法（nix-shell 裡，先 `aws login`）：
#   nlu/aws/train_aws.sh <base ckpt> <train.jsonl> <out ckpt> [epochs] [micro_batch]
# 機型：g6e.xlarge（L40S 48GB，約 1.9 USD/小時）→ 拿不到改 g5.xlarge（A10G 24GB）→ g6.xlarge（L4 24GB）。
# 保險：VM 開機 4 小時後自己關機並刪除，就算這支腳本中途死掉也不會一直計費。
set -euo pipefail
BASE=$1; DATA=$2; OUT=$3; EPOCHS=${4:-1}; MB=${5:-64}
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

echo "== 打包 $BASE（不含 checkpoint_latest）+ $DATA"
tar -C "$(dirname "$BASE")" --exclude=checkpoint_latest -cf "$TMP/base.tar" "$(basename "$BASE")"
cp "$DATA" "$TMP/train.jsonl"

# 金鑰（只存在本機）與只開 SSH 給自己 IP 的防火牆
if [ ! -f "$KEY" ]; then
  aws ec2 delete-key-pair --key-name "$NAME" >/dev/null 2>&1 || true
  aws ec2 create-key-pair --key-name "$NAME" --query KeyMaterial --output text > "$KEY"; chmod 600 "$KEY"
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
until "${SSH[@]}" true 2>/dev/null; do sleep 10; done
"${SSH[@]}" nvidia-smi --query-gpu=name,memory.total --format=csv

scp -i "$KEY" -o UserKnownHostsFile="$TMP/known" "$TMP/base.tar" "$TMP/train.jsonl" nlu/train_fast.py ubuntu@"$IP":
"${SSH[@]}" bash -s <<SH
set -euo pipefail
tar -xf base.tar
curl -LsSf https://astral.sh/uv/install.sh | sh >/dev/null
export PATH=\$HOME/.local/bin:\$PATH
uv venv -q -p 3.12 venv && . venv/bin/activate && uv pip install -q laya==0.6.0
echo "== 開始訓練（\$(date +%T)）"
python train_fast.py --data train.jsonl --base $(basename "$BASE") --out out --epochs $EPOCHS --micro-batch $MB --grad-accum 1
tar --exclude=checkpoint_latest -cf out.tar out
SH
echo "== 下載（$(date +%T)）"
scp -i "$KEY" -o UserKnownHostsFile="$TMP/known" ubuntu@"$IP":out.tar "$TMP/out.tar"
rm -rf "$OUT"; mkdir -p "$OUT"; tar -xf "$TMP/out.tar" -C "$OUT" --strip-components=1
echo "== 完成：$OUT（$(date +%T)）"
