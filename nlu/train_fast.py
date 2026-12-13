"""比 laya-train 快的微調：關掉 gradient checkpointing（4070 的記憶體夠），可以只跑 1 輪、不做前後評測。

  python nlu/train_fast.py --data data/nlu/train_v5.jsonl --base nlu/ckpt_v3 --out nlu/ckpt_v5 --epochs 1
"""
import argparse

from laya.train import TrainConfig, finetune

ap = argparse.ArgumentParser()
ap.add_argument("--data", required=True)
ap.add_argument("--base", required=True)
ap.add_argument("--out", required=True)
ap.add_argument("--eval")
ap.add_argument("--epochs", type=int, default=1)
ap.add_argument("--micro-batch", type=int, default=32)
ap.add_argument("--grad-accum", type=int, default=2)
ap.add_argument("--checkpointing", action="store_true", help="記憶體不夠時打開")
a = ap.parse_args()
cfg = TrainConfig(epochs=a.epochs, micro_batch=a.micro_batch, grad_accum=a.grad_accum,
                  gradient_checkpointing=a.checkpointing, eval_data=a.eval)
print(finetune(a.data, a.base, a.out, cfg))
